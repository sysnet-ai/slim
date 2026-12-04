let s:max_retries = 3
let s:token_cache = {}

" ------------------------------
" Tokens
" ------------------------------

" A workspace token in login.slima / workspace.slimc is either the token
" itself (xoxp-...) or a reference to where it is kept:
"   keychain:<service>  macOS Keychain item, added with
"                       security add-generic-password -a "$USER" -s <service> -w
"   env:<VAR>           an environment variable
" Returns the real token, or '' if the reference can't be resolved.
function! slim#util#resolveToken(ref) abort
    if a:ref =~# '^keychain:'
        if !has_key(s:token_cache, a:ref)
            let l:service = matchstr(a:ref, '^keychain:\zs.*')
            let l:token = trim(system('security find-generic-password -w -s ' . shellescape(l:service)))
            if v:shell_error || empty(l:token)
                return ''
            endif
            let s:token_cache[a:ref] = l:token
        endif
        return s:token_cache[a:ref]
    elseif a:ref =~# '^env:'
        let l:value = getenv(matchstr(a:ref, '^env:\zs.*'))
        return l:value is v:null ? '' : l:value
    endif
    return a:ref
endfunction

" The token reference for the workspace that is currently open
function! slim#util#currentToken() abort
    return get(g:id_map.slim_workspace, g:current_workspace, '')
endfunction

" ------------------------------
" Slack Web API
" ------------------------------
" Requests are fed to curl as a config file on stdin: the token travels in an
" Authorization header and never shows up in the process list, and every
" param is url-encoded. Nothing here throws: failures come back as
" {'ok': v:false, 'error': '...'}.

" Quote a value for a curl config file (see `man curl`, -K/--config)
function! s:curlQuote(value) abort
    let l:v = escape('' . a:value, '\"')
    let l:v = substitute(l:v, "\r", '\\r', 'g')
    let l:v = substitute(l:v, "\n", '\\n', 'g')
    let l:v = substitute(l:v, "\t", '\\t', 'g')
    return '"' . l:v . '"'
endfunction

function! s:buildConfig(token, method, params, header_file) abort
    let l:config = [
        \ 'silent',
        \ 'show-error',
        \ 'request = "POST"',
        \ 'header = ' . s:curlQuote('Authorization: Bearer ' . a:token),
        \ 'dump-header = ' . s:curlQuote(a:header_file),
        \ 'write-out = "\n%{http_code}"',
        \ ]
    for [l:key, l:value] in items(a:params)
        call add(l:config, 'data-urlencode = ' . s:curlQuote(l:key . '=' . l:value))
    endfor
    call add(l:config, 'url = ' . s:curlQuote('https://slack.com/api/' . a:method))
    return join(l:config, "\n") . "\n"
endfunction

" Turn curl's output into a response. Returns {'retry_after': seconds} when
" Slack rate limited the request and it may be retried.
function! s:parseResponse(output, header_file, attempt) abort
    let l:status = matchstr(a:output, '\d\+\s*$')
    let l:body = substitute(a:output, '\n\d\+\s*$', '', '')

    if l:status ==# '429' && a:attempt < s:max_retries
        let l:headers = filereadable(a:header_file) ? join(readfile(a:header_file), "\n") : ''
        let l:retry_after = matchstr(l:headers, '\c\nretry-after:\s*\zs\d\+')
        return {'retry_after': empty(l:retry_after) ? 5 : str2nr(l:retry_after)}
    endif
    if empty(l:status) || l:status ==# '000'
        return {'ok': v:false, 'error': 'curl_failed: ' . trim(a:output)}
    endif

    try
        let l:decoded = json_decode(l:body)
    catch
        return {'ok': v:false, 'error': 'bad_response (HTTP ' . l:status . ')'}
    endtry
    if type(l:decoded) != v:t_dict
        return {'ok': v:false, 'error': 'bad_response (HTTP ' . l:status . ')'}
    endif
    if !get(l:decoded, 'ok', v:false) && !has_key(l:decoded, 'error')
        let l:decoded.error = 'unknown_error (HTTP ' . l:status . ')'
    endif
    return l:decoded
endfunction

" Call a Slack Web API method and wait for the decoded response.
"   token:  a token or token reference (see slim#util#resolveToken)
"   method: the API method name, e.g. 'conversations.history'
"   params: dictionary of arguments
function! slim#util#api(token, method, params) abort
    let l:token = slim#util#resolveToken(a:token)
    if empty(l:token)
        return {'ok': v:false, 'error': 'no_token (could not resolve ' . matchstr(a:token, '^\a\+:\S*') . ')'}
    endif

    let l:header_file = tempname()
    let l:config = s:buildConfig(l:token, a:method, a:params, l:header_file)
    try
        let l:attempt = 0
        while 1
            let l:response = s:parseResponse(system('curl -K -', l:config), l:header_file, l:attempt)
            if !has_key(l:response, 'retry_after')
                return l:response
            endif
            let l:attempt += 1
            echom 'slim: rate limited by Slack on ' . a:method . ', retrying in ' . l:response.retry_after . 's'
            execute 'sleep ' . l:response.retry_after
        endwhile
    finally
        call delete(l:header_file)
    endtry
endfunction

" Call a Slack Web API method in the background; Vim stays responsive.
" Callback receives the decoded response (same shape as slim#util#api).
function! slim#util#apiAsync(token, method, params, Callback, ...) abort
    let l:attempt = a:0 ? a:1 : 0
    let l:token = slim#util#resolveToken(a:token)
    if empty(l:token)
        call s:deliver(a:Callback, {'ok': v:false, 'error': 'no_token (could not resolve ' . matchstr(a:token, '^\a\+:\S*') . ')'})
        return
    endif

    let l:request = {
        \ 'args': [a:token, a:method, a:params, a:Callback],
        \ 'attempt': l:attempt,
        \ 'header_file': tempname(),
        \ 'output': [],
        \ }
    let l:job = job_start(['curl', '-K', '-'], {
        \ 'in_io': 'pipe',
        \ 'out_mode': 'raw',
        \ 'err_io': 'out',
        \ 'out_cb': function('s:onOutput', [l:request]),
        \ 'close_cb': function('s:onClose', [l:request]),
        \ })
    if job_status(l:job) ==# 'fail'
        call s:deliver(a:Callback, {'ok': v:false, 'error': 'curl_failed: could not start curl'})
        return
    endif
    call ch_sendraw(l:job, s:buildConfig(l:token, a:method, a:params, l:request.header_file))
    call ch_close_in(l:job)
endfunction

function! s:onOutput(request, channel, data) abort
    call add(a:request.output, a:data)
endfunction

function! s:onClose(request, channel) abort
    " Drain anything the channel still holds before it is gone
    while ch_status(a:channel, {'part': 'out'}) ==# 'buffered'
        call add(a:request.output, ch_readraw(a:channel))
    endwhile
    let l:response = s:parseResponse(join(a:request.output, ''), a:request.header_file, a:request.attempt)
    call delete(a:request.header_file)

    if has_key(l:response, 'retry_after')
        echom 'slim: rate limited by Slack on ' . a:request.args[1] . ', retrying in ' . l:response.retry_after . 's'
        call timer_start(l:response.retry_after * 1000,
            \ {timer -> call('slim#util#apiAsync', a:request.args + [a:request.attempt + 1])})
        return
    endif
    call s:deliver(a:request.args[3], l:response)
endfunction

" Run a callback, reporting its errors instead of losing them inside a job
function! s:deliver(Callback, response) abort
    try
        call a:Callback(a:response)
    catch
        echohl ErrorMsg | echom 'slim: ' . v:exception . ' (' . v:throwpoint . ')' | echohl None
    endtry
endfunction

" Call a paginated Slack method and collect every page.
"   key: the list field in each response, e.g. 'members' or 'channels'
" Returns {'ok': v:true, key: [all items]} or the first failed response.
function! slim#util#apiPaged(token, method, params, key) abort
    let l:params = extend({'limit': 200}, a:params)
    let l:items = []
    while 1
        let l:response = slim#util#api(a:token, a:method, l:params)
        if !get(l:response, 'ok', v:false)
            return l:response
        endif
        call extend(l:items, get(l:response, a:key, []))
        let l:cursor = get(get(l:response, 'response_metadata', {}), 'next_cursor', '')
        if empty(l:cursor)
            break
        endif
        let l:params.cursor = l:cursor
    endwhile
    return {'ok': v:true, a:key: l:items}
endfunction

" Describe a failed response for the user: the missing scope if Slack says
" which one, otherwise the error code.
function! slim#util#errorText(response) abort
    if has_key(a:response, 'needed')
        return 'missing_scope (needs ' . a:response.needed . ')'
    endif
    return get(a:response, 'error', 'unknown_error')
endfunction

" Read in the app config file and write all keys found in 
"  data that exist within the file
function! slim#util#updateConfig(env, data)
    if len(a:data) < 1
        return
    endif

    let l:file_name = g:data_path . '/app_state.vim'
    let l:current_list = readfile(l:file_name)
    let l:new_list = []
    for l:line in l:current_list
        let l:key = matchstr(l:line, 'let\s\zs.*\ze=')
        if has_key(a:data, l:key)
            let l:current_data = get(a:data,l:key)
            if type(l:current_data) ==# 4
                let l:new_line = ':let '.l:key.'={'
                for [l:_key, l:_value] in items(l:current_data)
                    let l:new_line = l:new_line .'"'. l:_key .'":"'. l:_value .'",'
                endfor
                let new_line = l:new_line . '}'
            else
                let l:new_line = substitute(l:line, '\".*\"', '"'.l:current_data.'"', "")
            endif
            call add(l:new_list, l:new_line)
        else
            call add(l:new_list, l:line)
        endif
    endfor
    call writefile(l:new_list, l:file_name)
endfunction

" Hey this is real dangerous as long as we are putting the workspace user tokens here
function! slim#util#loadIdMap()
    let g:id_map = {'slim_channel':{}, 'slack_channel':{}, 'slim_workspace':{}, 'slack_workspace':{}, 'slack_member':{}, 'slim_member':{}}

    if !filereadable(g:data_path . '/workspaces/workspace.slimc')
        return 0
    endif

    let l:workspace_list = readfile(g:data_path . '/workspaces/workspace.slimc')
    for l:line in l:workspace_list
        let l:key = matchstr(l:line, '\[=\zs.*\ze=\]')
        let l:name = matchstr(l:line, '\[\s\zs.*\ze\s\]')
        if !empty(l:key) || !empty(l:name)
            let g:id_map['slack_workspace'][l:key] = l:name
            let g:id_map['slim_workspace'][l:name] = l:key
        endif
    endfor

    if empty(g:id_map.slim_workspace)
        return 0
    end
    if !exists('g:current_workspace')
        let g:current_workspace = keys(g:id_map.slim_workspace)[0]
    endif
    if empty(get(g:id_map.slim_workspace, g:current_workspace, ''))
        let g:current_workspace = keys(g:id_map.slim_workspace)[0]
    end
    if !has_key(g:id_map.slim_workspace, g:current_workspace)
        return 0
    endif

    let l:workspace_dir = g:data_path . '/workspaces/' .g:current_workspace 

    let l:channel_file_name = l:workspace_dir. '/channel.slimc'
    if !filereadable(l:channel_file_name)
        call writefile([], l:channel_file_name)
    endif
    let l:channel_list = readfile(l:channel_file_name)
    for l:line in l:channel_list
        let l:key = matchstr(l:line, '\[=\zs.*\ze=\]')
        let l:name = matchstr(l:line, '[\#\|🔒\|\@]\s\zs.*\ze\s')
        if !empty(l:key) || !empty(l:name)
            let g:id_map['slack_channel'][l:key] = l:name
            let g:id_map['slim_channel'][l:name] = l:key
        endif
    endfor

    let l:member_file_name = l:workspace_dir.'/member.slimc'
    if !filereadable(l:member_file_name)
        call writefile([], l:member_file_name)
    endif
    let l:member_list = readfile(l:member_file_name)
    for l:line in l:member_list
        let l:key = matchstr(l:line, '\[=\zs.*\ze=\]')
        let l:name = matchstr(l:line, '^\zs.*\ze\s')
        if !empty(l:key) || !empty(l:name)
            let g:id_map['slack_member'][l:key] = l:name
            let g:id_map['slim_member'][l:name] = l:key
        endif
    endfor
    return 1
endfunction
