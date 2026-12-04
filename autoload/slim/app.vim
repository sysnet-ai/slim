" The Slack tab: workspace list and channel list on the left, the current
" channel's messages (.slimv) on the right with the write buffer (.slime)
" below it. Files are named by Slack channel id; a thread's files by
" <channel id>_<thread ts>.

" Window ids of the four panes, set by slim#app#init()
let g:slim_wins = get(g:, 'slim_wins', {})

let s:poll_timer = -1
" The open thread, {} when showing the channel: {'channel': id, 'ts': thread ts}
let s:thread = {}
" Per view: {'latest': ts of the newest message shown, 'day': last day shown}
let s:history = {}
" Views with a request in flight, so polls don't pile up
let s:loading = {}
" Bot names by bot id, and ids Slack couldn't tell us about
let s:bot_names = {}
let s:failed_lookups = {}
" conversations.mark needs *:write scopes; stop trying once Slack refuses
let s:mark_read_disabled = 0

" ------------------------------
" Layout
" ------------------------------

function! slim#app#init()
    let g:current_workspace_channel = s:resolveChannel(g:current_workspace_channel)
    call slim#util#updateConfig('', {
        \ 'g:current_workspace': g:current_workspace,
        \ 'g:current_workspace_channel': g:current_workspace_channel,
        \ })
    let s:thread = {}
    let l:channel = g:current_workspace_channel

    tabnew
    let g:slim_wins = {}

    nnoremap <leader>q :call slim#app#quit()<CR>
    nnoremap <leader>l :call slim#app#refresh()<CR>
    nnoremap <leader>b :call win_gotoid(g:slim_wins.editor)<CR>GA
    nnoremap <leader>c :call win_gotoid(g:slim_wins.list)<CR>/

    " Split open our windows and arrange them
    call s:openEditor(l:channel)
    let g:slim_wins.editor = win_getid()
    call s:openView(l:channel, 'sp')
    let g:slim_wins.channel = win_getid()
    call s:openChannelList()
    let g:slim_wins.list = win_getid()
    wincmd H
    vertical resize 30
    call s:openWorkspaceList()
    let g:slim_wins.workspaces = win_getid()
    resize 12
    call win_gotoid(g:slim_wins.editor)
    resize 8

    call slim#app#loadHistory(l:channel)
    call s:startPolling()
endfunction

function! slim#app#quit()
    call s:stopPolling()
    if s:isOpen()
        call win_gotoid(g:slim_wins.channel)
        tabclose
    endif
endfunction

" The Slack tab is open (in any tab page)
function! s:isOpen()
    return !empty(g:slim_wins) && win_id2tabwin(get(g:slim_wins, 'channel', 0)) != [0, 0]
endfunction

" The Slack tab is the one being looked at
function! s:isVisible()
    return !empty(g:slim_wins) && win_id2win(get(g:slim_wins, 'channel', 0)) > 0
endfunction

" What the message pane shows: a channel id, or <channel id>_<thread ts>
function! s:currentView()
    return empty(s:thread) ? g:current_workspace_channel : s:thread.channel . '_' . s:thread.ts
endfunction

function! s:viewPath(view, extension)
    return g:data_path . '/workspaces/' . g:current_workspace . '/channels/' . a:view . '.' . a:extension
endfunction

function! s:openEditor(view)
    execute 'edit ' . fnameescape(s:viewPath(a:view, 'slime'))
    inoremap <buffer> <ESC> <ESC>:w<CR>
    nnoremap <buffer> <leader>w :call slim#app#sendBuffer()<CR>
endfunction

function! s:openView(view, command)
    let l:path = s:viewPath(a:view, 'slimv')
    if !filereadable(l:path)
        call writefile(['Loading…'], l:path)
    endif
    execute a:command . ' ' . fnameescape(l:path)
    nnoremap <buffer> <CR> :call slim#app#openThread()<CR>
    nnoremap <buffer> <BS> :call slim#app#closeThread()<CR>
endfunction

function! s:openChannelList()
    execute 'sp ' . fnameescape(g:data_path . '/workspaces/' . g:current_workspace . '/channel.slimc')
    nnoremap <buffer> <CR> :call slim#app#changeChannel(matchstr(getline('.'), '\[=\zs.\{-}\ze=\]'))<CR>
endfunction

function! s:openWorkspaceList()
    execute 'sp ' . fnameescape(g:data_path . '/workspaces/workspace.slimc')
    nnoremap <buffer> <CR> 0f[2lvt]h"wy:call slim#app#changeWorkspace(@w)<CR>
    call s:loadWorkspaceMappings()
endfunction

" Show a view in the message pane and its draft in the write pane
function! s:showView(view)
    call win_execute(g:slim_wins.editor, 'silent! update')
    let l:return_to = win_getid()
    call win_gotoid(g:slim_wins.channel)
    call s:openView(a:view, 'edit')
    call win_gotoid(g:slim_wins.editor)
    call s:openEditor(a:view)
    call win_gotoid(l:return_to)
endfunction

" Channel ids are stored now; older app_state.vim files hold a channel name.
" Returns a channel id that exists in this workspace.
function! s:resolveChannel(channel)
    if has_key(g:id_map.slack_channel, a:channel)
        return a:channel
    endif
    if has_key(g:id_map.slim_channel, a:channel)
        return g:id_map.slim_channel[a:channel]
    endif
    return keys(g:id_map.slack_channel)[0]
endfunction

" Statusline text for message and write buffers
function! slim#app#channelTitle()
    let l:view = expand('%:t:r')
    let l:channel = matchstr(l:view, '^[^_]*')
    let l:name = get(g:id_map.slack_channel, l:channel, l:channel)
    let l:in_thread = l:view =~# '_'
    if &filetype ==# 'slime'
        return (l:in_thread ? 'Reply in thread in ' : 'Write to ') . l:name
    endif
    return l:in_thread ? 'Thread in ' . l:name . '   (<BS> back)' : l:name . '   (<CR> on a message opens its thread)'
endfunction

" ------------------------------
" Channels and threads
" ------------------------------

function! slim#app#changeChannel(channel)
    if empty(a:channel) || !has_key(g:id_map.slack_channel, a:channel) || !s:isOpen()
        return
    endif
    if g:current_workspace_channel ==# a:channel && empty(s:thread)
        call win_gotoid(g:slim_wins.editor)
        return
    endif

    let s:thread = {}
    let g:current_workspace_channel = a:channel
    call slim#util#updateConfig('', {'g:current_workspace_channel': a:channel})
    call s:showView(a:channel)
    " Re-highlight the selected channel in the list
    call win_execute(g:slim_wins.list, 'set syntax=slimc')
    call slim#app#loadHistory(a:channel)
endfunction

" Open the thread of the message under the cursor in the message pane
function! slim#app#openThread()
    if !empty(s:thread) || !s:isOpen()
        return
    endif
    let l:header = search('\[=\S* \d\+\.\d\+=\]$', 'bcnW')
    if l:header == 0
        return
    endif
    let l:ts = matchstr(getline(l:header), '\[=\S* \zs\d\+\.\d\+\ze=\]$')
    let s:thread = {'channel': g:current_workspace_channel, 'ts': l:ts}
    call s:showView(s:currentView())
    call slim#app#loadHistory(s:currentView())
endfunction

" Back from a thread to its channel
function! slim#app#closeThread()
    if empty(s:thread) || !s:isOpen()
        return
    endif
    let s:thread = {}
    call s:showView(g:current_workspace_channel)
    call win_execute(g:slim_wins.channel, 'normal! G')
    call s:poll()
endfunction

function! slim#app#changeWorkspace(workspace)
    if g:current_workspace ==# a:workspace
        return
    endif
    call slim#util#updateConfig('',{'g:current_workspace': a:workspace, 'g:current_workspace_channel': ''})
    call slim#app#quit()
    call slim#StartSlack()
endfunction

function! s:loadWorkspaceMappings()
    let l:workspaces = readfile(g:data_path.'/workspaces/workspace.slimc')
    for l:workspace in l:workspaces
        let l:mapping = matchstr(l:workspace,'^\zs.*\ze\s[\s')
        let l:workspace_name = matchstr(l:workspace,'\[\s\zs.*\ze\s\]')
        if !empty(l:mapping) && !empty(l:workspace_name)
            exe 'nnoremap '.l:mapping.' :call slim#app#changeWorkspace("'.l:workspace_name.'")'.'<CR>'
        endif
    endfor
endfunction

" ------------------------------
" Sending
" ------------------------------

" Send the write buffer to the current channel, or as a reply when a thread
" is open. The text stays in the buffer until Slack confirms it was posted.
function! slim#app#sendBuffer()
    let l:text = trim(join(getline(1, '$'), "\n"))
    if empty(l:text)
        return
    endif
    let l:view = expand('%:t:r')
    let l:params = {'channel': matchstr(l:view, '^[^_]*'), 'text': l:text}
    if l:view =~# '_'
        let l:params.thread_ts = matchstr(l:view, '_\zs.*')
    endif
    echo 'slim: sending…'
    call slim#util#apiAsync(slim#util#currentToken(), 'chat.postMessage', l:params,
        \ function('s:onSent', [bufnr('%'), l:view]))
endfunction

function! s:onSent(bufnr, view, response)
    if !get(a:response, 'ok', v:false)
        echohl ErrorMsg | echom 'slim: message not sent: ' . slim#util#errorText(a:response) | echohl None
        return
    endif
    echo ''
    if bufexists(a:bufnr)
        call deletebufline(a:bufnr, 1, '$')
        if bufwinid(a:bufnr) != -1
            call win_execute(bufwinid(a:bufnr), 'silent! write')
        endif
    endif
    if a:view ==# s:currentView()
        call s:poll()
    endif
endfunction

" Send text to a channel (id or name) without touching any buffer
function! slim#app#sendMessage(text, channel)
    let l:channel = has_key(g:id_map.slim_channel, a:channel) ? g:id_map.slim_channel[a:channel] : a:channel
    call slim#util#apiAsync(slim#util#currentToken(), 'chat.postMessage',
        \ {'channel': l:channel, 'text': a:text},
        \ function('s:onSent', [-1, l:channel]))
endfunction

" ------------------------------
" Loading messages
" ------------------------------

function! slim#app#refresh()
    call slim#app#loadHistory(s:currentView())
endfunction

" Kept for old mappings: load a channel by name or id
function! slim#app#requestChannelHistory(channel)
    call slim#app#loadHistory(s:resolveChannel(a:channel))
endfunction

" Fetch the latest messages of a view and rewrite its .slimv file
function! slim#app#loadHistory(view)
    let s:loading[a:view] = 1
    if a:view =~# '_'
        let [l:channel, l:ts] = split(a:view, '_')
        call slim#util#apiAsync(slim#util#currentToken(), 'conversations.replies',
            \ {'channel': l:channel, 'ts': l:ts, 'limit': 200},
            \ function('s:onMessages', [a:view, 0]))
    else
        call slim#util#apiAsync(slim#util#currentToken(), 'conversations.history',
            \ {'channel': a:view, 'limit': 100},
            \ function('s:onMessages', [a:view, 0]))
    endif
endfunction

" Channels: fetch only messages newer than the last one shown and append
" them. Threads are small, so they are reloaded and rewritten if changed.
function! s:poll(...)
    if !s:isOpen()
        call s:stopPolling()
        return
    endif
    let l:view = s:currentView()
    if !s:isVisible() || get(s:loading, l:view, 0)
        return
    endif
    if l:view =~# '_' || !has_key(s:history, l:view)
        call slim#app#loadHistory(l:view)
        return
    endif
    let s:loading[l:view] = 1
    call slim#util#apiAsync(slim#util#currentToken(), 'conversations.history',
        \ {'channel': l:view, 'oldest': s:history[l:view].latest, 'limit': 100},
        \ function('s:onMessages', [l:view, 1]))
endfunction

function! s:startPolling()
    call s:stopPolling()
    let l:seconds = get(g:, 'slim_poll_interval', 15)
    let s:poll_timer = timer_start(l:seconds * 1000, function('s:poll'), {'repeat': -1})
endfunction

function! s:stopPolling()
    if s:poll_timer != -1
        call timer_stop(s:poll_timer)
        let s:poll_timer = -1
    endif
endfunction

function! s:onMessages(view, append, response)
    if !get(a:response, 'ok', v:false)
        let s:loading[a:view] = 0
        let l:channel = matchstr(a:view, '^[^_]*')
        echohl ErrorMsg
        echom 'slim: could not load ' . get(g:id_map.slack_channel, l:channel, l:channel) . ': ' . slim#util#errorText(a:response)
        echohl None
        return
    endif

    " conversations.history is newest first, conversations.replies oldest first
    let l:messages = get(a:response, 'messages', [])
    if a:view !~# '_'
        call reverse(l:messages)
    endif
    if a:append && empty(l:messages)
        let s:loading[a:view] = 0
        return
    endif
    call s:resolveNames(l:messages, function('s:render', [a:view, a:append, l:messages]))
endfunction

function! s:render(view, append, messages)
    let s:loading[a:view] = 0
    let l:state = a:append ? s:history[a:view] : {'latest': printf('%d.000000', localtime()), 'day': ''}
    let l:lines = []
    for l:message in a:messages
        call extend(l:lines, slim#format#message(l:message, s:authorName(l:message), l:state))
        let l:state.latest = l:message.ts
    endfor
    let s:history[a:view] = l:state

    let l:path = s:viewPath(a:view, 'slimv')
    if a:append
        call writefile(l:lines, l:path, 'a')
    else
        if empty(l:lines)
            let l:lines = ['No messages yet']
        endif
        " Thread polls reload everything; only rewrite when something changed
        if !filereadable(l:path) || readfile(l:path) !=# l:lines
            call writefile(l:lines, l:path)
        endif
    endif
    call s:reloadView(a:view, !a:append && a:view !~# '_')
    if a:view !~# '_' && !empty(a:messages)
        call s:markRead(a:view, l:state.latest)
    endif
endfunction

" Show the rewritten file in the message pane; follow new messages when the
" cursor was already at the bottom (or on a fresh channel load)
function! s:reloadView(view, to_bottom)
    if !s:isOpen() || a:view !=# s:currentView()
        return
    endif
    let l:win = g:slim_wins.channel
    let l:at_bottom = a:to_bottom || line('.', l:win) >= line('$', l:win) - 1
    call win_execute(l:win, 'silent! checktime ' . winbufnr(l:win))
    if l:at_bottom
        call win_execute(l:win, 'normal! G')
    endif
    redraw
endfunction

" Tell Slack the channel has been read up to ts, so other clients clear it
function! s:markRead(channel, ts)
    if s:mark_read_disabled || !s:isVisible() || a:channel !=# s:currentView()
        return
    endif
    call slim#util#apiAsync(slim#util#currentToken(), 'conversations.mark',
        \ {'channel': a:channel, 'ts': a:ts}, function('s:onMarked'))
endfunction

function! s:onMarked(response)
    if !get(a:response, 'ok', v:false) && get(a:response, 'error', '') ==# 'missing_scope'
        let s:mark_read_disabled = 1
        echom 'slim: not marking channels read; add the channels:write, groups:write, im:write and mpim:write user scopes to enable it'
    endif
endfunction

" ------------------------------
" Names
" ------------------------------

" Look up, in the background and in parallel, every author and mentioned
" user or bot we have no name for; then call Then(). Found users are added
" to member.slimc so they are known next time.
function! s:resolveNames(messages, Then)
    let l:users = {}
    let l:bots = {}
    for l:message in a:messages
        for l:id in (has_key(l:message, 'user') ? [l:message.user] : []) + slim#format#mentionedUsers(l:message)
            if !has_key(g:id_map.slack_member, l:id) && !has_key(s:failed_lookups, l:id)
                let l:users[l:id] = 1
            endif
        endfor
        let l:bot_id = get(l:message, 'bot_id', '')
        if !has_key(l:message, 'user') && !empty(l:bot_id) && empty(s:namedInMessage(l:message))
            \ && !has_key(s:bot_names, l:bot_id) && !has_key(s:failed_lookups, l:bot_id)
            let l:bots[l:bot_id] = 1
        endif
    endfor

    let l:pending = {'count': len(l:users) + len(l:bots), 'then': a:Then}
    if l:pending.count == 0
        call a:Then()
        return
    endif
    let l:token = slim#util#currentToken()
    for l:id in keys(l:users)
        call slim#util#apiAsync(l:token, 'users.info', {'user': l:id}, function('s:onUserInfo', [l:id, l:pending]))
    endfor
    for l:id in keys(l:bots)
        call slim#util#apiAsync(l:token, 'bots.info', {'bot': l:id}, function('s:onBotInfo', [l:id, l:pending]))
    endfor
endfunction

function! s:onUserInfo(id, pending, response)
    let l:user = get(a:response, 'user', {})
    let l:name = get(l:user, 'real_name', '')
    if empty(l:name)
        let l:name = get(get(l:user, 'profile', {}), 'real_name', get(l:user, 'name', ''))
    endif
    if empty(l:name)
        let s:failed_lookups[a:id] = 1
    else
        let g:id_map.slack_member[a:id] = l:name
        let g:id_map.slim_member[l:name] = a:id
        call writefile([l:name . ' [=' . a:id . '=]'],
            \ g:data_path . '/workspaces/' . g:current_workspace . '/member.slimc', 'a')
    endif
    call s:lookupDone(a:pending)
endfunction

function! s:onBotInfo(id, pending, response)
    let l:name = get(get(a:response, 'bot', {}), 'name', '')
    if empty(l:name)
        let s:failed_lookups[a:id] = 1
    else
        let s:bot_names[a:id] = l:name
    endif
    call s:lookupDone(a:pending)
endfunction

function! s:lookupDone(pending)
    let a:pending.count -= 1
    if a:pending.count == 0
        call a:pending.then()
    endif
endfunction

" A bot or app name carried by the message itself
function! s:namedInMessage(message)
    let l:name = get(get(a:message, 'bot_profile', {}), 'name', '')
    return empty(l:name) ? get(a:message, 'username', '') : l:name
endfunction

" Name to show for a message: the member's name, or the bot/app that sent it
function! s:authorName(message)
    if has_key(a:message, 'user')
        return get(g:id_map.slack_member, a:message.user, a:message.user)
    endif
    let l:name = s:namedInMessage(a:message)
    if empty(l:name)
        let l:name = get(s:bot_names, get(a:message, 'bot_id', ''), '')
    endif
    return empty(l:name) ? 'Bot' : l:name
endfunction
