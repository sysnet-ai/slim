" The Slack tab: workspace list and channel list on the left, the current
" channel's messages (.slimv) on the right with the write buffer (.slime)
" below it. Channel files are named by Slack channel id.

" Window ids of the four panes, set by slim#app#init()
let g:slim_wins = get(g:, 'slim_wins', {})

let s:poll_timer = -1
" Per channel id: {'latest': ts of the newest message shown, 'day': last day shown}
let s:history = {}
" Channel ids with a request in flight, so polls don't pile up
let s:loading = {}

" ------------------------------
" Layout
" ------------------------------

function! slim#app#init()
    let g:current_workspace_channel = s:resolveChannel(g:current_workspace_channel)
    call slim#util#updateConfig('', {
        \ 'g:current_workspace': g:current_workspace,
        \ 'g:current_workspace_channel': g:current_workspace_channel,
        \ })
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
    call s:openChannel(l:channel, 'sp')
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

function! s:channelPath(channel, extension)
    return g:data_path . '/workspaces/' . g:current_workspace . '/channels/' . a:channel . '.' . a:extension
endfunction

function! s:openEditor(channel)
    execute 'edit ' . fnameescape(s:channelPath(a:channel, 'slime'))
    inoremap <buffer> <ESC> <ESC>:w<CR>
    nnoremap <buffer> <leader>w :call slim#app#sendBuffer()<CR>
endfunction

function! s:openChannel(channel, command)
    let l:path = s:channelPath(a:channel, 'slimv')
    if !filereadable(l:path)
        call writefile(['Loading…'], l:path)
    endif
    execute a:command . ' ' . fnameescape(l:path)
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

" Statusline text for channel and write buffers: the channel's name
function! slim#app#channelTitle()
    let l:id = expand('%:t:r')
    let l:name = get(g:id_map.slack_channel, l:id, l:id)
    return &filetype ==# 'slime' ? 'Write to ' . l:name : l:name
endfunction

" ------------------------------
" Channels
" ------------------------------

function! slim#app#changeChannel(channel)
    if empty(a:channel) || !has_key(g:id_map.slack_channel, a:channel)
        return
    endif
    if !s:isOpen()
        return
    endif
    if g:current_workspace_channel ==# a:channel
        call win_gotoid(g:slim_wins.editor)
        return
    endif

    " Keep the draft for the channel we are leaving
    call win_execute(g:slim_wins.editor, 'silent! update')

    let g:current_workspace_channel = a:channel
    call slim#util#updateConfig('', {'g:current_workspace_channel': a:channel})

    call win_gotoid(g:slim_wins.channel)
    call s:openChannel(a:channel, 'edit')
    call win_gotoid(g:slim_wins.editor)
    call s:openEditor(a:channel)
    " Re-highlight the selected channel in the list
    call win_execute(g:slim_wins.list, 'set syntax=slimc')

    call slim#app#loadHistory(a:channel)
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

" Send the write buffer to the current channel. The text stays in the
" buffer until Slack confirms it was posted.
function! slim#app#sendBuffer()
    let l:text = trim(join(getline(1, '$'), "\n"))
    if empty(l:text)
        return
    endif
    let l:channel = g:current_workspace_channel
    echo 'slim: sending…'
    call slim#util#apiAsync(slim#util#currentToken(), 'chat.postMessage',
        \ {'channel': l:channel, 'text': l:text},
        \ function('s:onSent', [bufnr('%'), l:channel]))
endfunction

function! s:onSent(bufnr, channel, response)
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
    if a:channel ==# g:current_workspace_channel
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
" History
" ------------------------------

function! slim#app#refresh()
    call slim#app#loadHistory(g:current_workspace_channel)
endfunction

" Kept for old mappings: load a channel by name or id
function! slim#app#requestChannelHistory(channel)
    call slim#app#loadHistory(s:resolveChannel(a:channel))
endfunction

" Fetch the latest messages of a channel and rewrite its .slimv file
function! slim#app#loadHistory(channel)
    let s:loading[a:channel] = 1
    call slim#util#apiAsync(slim#util#currentToken(), 'conversations.history',
        \ {'channel': a:channel, 'limit': 100},
        \ function('s:onHistory', [a:channel, 0]))
endfunction

" Fetch only messages newer than the last one shown and append them
function! s:poll(...)
    if !s:isOpen()
        call s:stopPolling()
        return
    endif
    let l:channel = g:current_workspace_channel
    if !s:isVisible() || get(s:loading, l:channel, 0)
        return
    endif
    if !has_key(s:history, l:channel)
        call slim#app#loadHistory(l:channel)
        return
    endif
    let s:loading[l:channel] = 1
    call slim#util#apiAsync(slim#util#currentToken(), 'conversations.history',
        \ {'channel': l:channel, 'oldest': s:history[l:channel].latest, 'limit': 100},
        \ function('s:onHistory', [l:channel, 1]))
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

function! s:onHistory(channel, append, response)
    let s:loading[a:channel] = 0
    if !get(a:response, 'ok', v:false)
        echohl ErrorMsg
        echom 'slim: could not load ' . get(g:id_map.slack_channel, a:channel, a:channel) . ': ' . slim#util#errorText(a:response)
        echohl None
        return
    endif

    let l:messages = reverse(get(a:response, 'messages', []))
    if a:append && empty(l:messages)
        return
    endif

    let l:state = a:append ? s:history[a:channel] : {'latest': printf('%d.000000', localtime()), 'day': ''}
    let l:lines = []
    for l:message in l:messages
        call extend(l:lines, slim#format#message(l:message, s:authorName(l:message), l:state))
        let l:state.latest = l:message.ts
    endfor
    let s:history[a:channel] = l:state

    let l:path = s:channelPath(a:channel, 'slimv')
    if a:append
        call writefile(l:lines, l:path, 'a')
    else
        call writefile(empty(l:lines) ? ['No messages yet'] : l:lines, l:path)
    endif
    call s:reloadChannel(a:channel, !a:append)
endfunction

" Show the rewritten file in the channel window; follow new messages when
" the cursor was already at the bottom (or on a fresh load)
function! s:reloadChannel(channel, to_bottom)
    if !s:isOpen() || a:channel !=# g:current_workspace_channel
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

" Name to show for a message: the member's name, or the bot/app that sent it
function! s:authorName(message)
    if has_key(a:message, 'user')
        return get(g:id_map.slack_member, a:message.user, a:message.user)
    endif
    let l:bot_name = get(get(a:message, 'bot_profile', {}), 'name', '')
    if empty(l:bot_name)
        let l:bot_name = get(a:message, 'username', '')
    endif
    if empty(l:bot_name) && has_key(a:message, 'bot_id')
        let l:bot_name = s:botName(a:message.bot_id)
    endif
    return empty(l:bot_name) ? 'Bot' : l:bot_name
endfunction

" Look up a bot's name once per session; '' when Slack can't tell us
let s:bot_names = {}
function! s:botName(bot_id)
    if !has_key(s:bot_names, a:bot_id)
        let l:response = slim#util#api(slim#util#currentToken(), 'bots.info', {'bot': a:bot_id})
        let s:bot_names[a:bot_id] = get(get(l:response, 'bot', {}), 'name', '')
    endif
    return s:bot_names[a:bot_id]
endfunction
