function! slim#app#init()
    tabe editor
    nnoremap <leader>q :tabc<CR>
    nnoremap <leader>l :call slim#app#requestChannelHistory(g:current_workspace_channel)<CR>:checktime<CR>
    nnoremap <leader>b <c-w>l<c-w>jA
    nnoremap <leader>c <c-w>h<c-w>j/

    if empty(g:current_workspace)
        let g:current_workspace = keys(g:id_map.slim_workspace)[0]
        call slim#util#updateConfig('', {"g:current_workspace": g:current_workspace})
    endif
    if empty(g:current_workspace_channel)
        let g:current_workspace_channel = keys(g:id_map.slim_channel)[0]
        call slim#util#updateConfig('', {"g:current_workspace_channel": g:current_workspace_channel})
    endif
    " Split open our windows and arrange them
    call s:openEditor(g:current_workspace, g:current_workspace_channel)
    call s:openChannel(g:current_workspace, g:current_workspace_channel)
    call s:openChannelList(g:current_workspace)
    execute "normal! \<c-w>H"
    vertical resize 30
    call s:openWorkspaceList()
    resize 12
    execute "normal! \<c-w>l"
    execute "normal! \<c-w>j"
    resize 8 
    " call s:StartListening(g:current_workspace, g:current_workspace_channel)
endfunction

function! s:openEditor(workspace, channel)
    execute 'e '.fnameescape(g:data_path 
        \ .'/workspaces/'
        \ .a:workspace
        \ .'/channels/'
        \ .a:channel
        \ .'.slime')
    inoremap <buffer> <ESC> <ESC>:w<CR>
    nnoremap <buffer> <leader>w ggVG"md:call slim#app#sendMessage(@m, '')<CR>:w<CR><c-w>kj<c-w>j
endfunction

function! s:openChannelList(workspace)
    execute 'sp '.fnameescape(g:data_path 
        \ .'/workspaces/'
        \ . a:workspace
        \ .'/channel.slimc')
    nnoremap <buffer> <CR> 0wvt[h"zy:call slim#app#changeChannel(@z)<CR>
endfunction

function! s:openChannel(workspace, channel)
    execute 'sp '.fnameescape(g:data_path 
        \ .'/workspaces/'
        \ .a:workspace
        \ .'/channels/'
        \ .a:channel
        \ .'.slimv')
    execute 'w'
    " call TailStart()
    " command! -nargs=0 TailStart call tail#start_tail()
endfunction

function! s:openWorkspaceList()
    execute 'sp '.fnameescape(g:data_path 
        \ .'/workspaces/'
        \ .'/workspace.slimc')
    nnoremap <buffer> <CR> 0f[2lvt]h"wy:call slim#app#changeWorkspace(@w)<CR>
    call s:loadWorkspaceMappings()
endfunction

function! slim#app#sendMessage(text, channel)
    if empty(a:channel)
        let l:channel_name = matchstr(expand('%:t'),'.*\ze\.')
    else
        let l:channel_name = a:channel
    endif
    let l:channel = get(g:id_map.slim_channel, l:channel_name, '')
    if empty(l:channel)
        echohl ErrorMsg | echom 'slim: unknown channel ' . l:channel_name | echohl None
        return
    endif

    let l:response = slim#util#api(slim#util#currentToken(), 'chat.postMessage', {
        \ 'channel': l:channel,
        \ 'text': a:text,
        \ })
    if !get(l:response, 'ok', v:false)
        echohl ErrorMsg | echom 'slim: message not sent: ' . slim#util#errorText(l:response) | echohl None
    endif
endfunction

function! slim#app#changeChannel(channel)
    if g:current_workspace_channel ==# a:channel
        return
    endif

    call slim#util#updateConfig('',{'g:current_workspace_channel': a:channel})
    tabclose
    call slim#StartSlack()
    exe "normal! \<c-w>kjk"
    " exe normal! \<c-w>h"
    " exe normal! /".@z."\<cr>"
    call slim#app#requestChannelHistory(g:current_workspace_channel)
endfunction

function! slim#app#changeWorkspace(workspace)
    if g:current_workspace ==# a:workspace
        return
    endif
    call slim#util#updateConfig('',{'g:current_workspace': a:workspace, 'g:current_workspace_channel': ''})
    tabclose
    call slim#StartSlack()
    exe "normal! \<c-w>h\<c-w>k"
    exe "normal! /".@w."\<cr>"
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

function! slim#app#requestChannelHistory(channel_name)
    let l:channel = get(g:id_map.slim_channel, a:channel_name, '')
    if empty(l:channel)
        echohl ErrorMsg | echom 'slim: unknown channel ' . a:channel_name | echohl None
        return
    endif

    let l:response = slim#util#api(slim#util#currentToken(), 'conversations.history', {
        \ 'channel': l:channel,
        \ 'limit': 100,
        \ })
    if !get(l:response, 'ok', v:false)
        echohl ErrorMsg | echom 'slim: could not load ' . a:channel_name . ': ' . slim#util#errorText(l:response) | echohl None
        return
    endif

    let l:lines = []
    for l:message in reverse(get(l:response, 'messages', []))
        let l:author_id = get(l:message, 'user', get(l:message, 'bot_id', ''))
        let l:text = map(split(get(l:message, 'text', ''), '\n'), '"  ".v:val')
        let l:time = strftime("%I:%M %p", str2nr(l:message.ts))

        call add(l:lines, s:authorName(l:message) . ' ' . l:time . ' [='.l:author_id.'=]')
        call add(l:lines, '-------')
        call extend(l:lines, l:text)
        call add(l:lines, '')
    endfor
    let l:file_path = g:data_path
        \ . '/workspaces/'
        \ . g:current_workspace
        \ . '/channels/'
        \ . a:channel_name.'.slimv'
    call writefile(l:lines, l:file_path)
    exe "normal! G"
endfunction
