
let s:max_retries = 3

" Quote a value for a curl config file (see `man curl`, -K/--config)
function! s:curlQuote(value) abort
    let l:v = escape('' . a:value, '\"')
    let l:v = substitute(l:v, "\r", '\\r', 'g')
    let l:v = substitute(l:v, "\n", '\\n', 'g')
    let l:v = substitute(l:v, "\t", '\\t', 'g')
    return '"' . l:v . '"'
endfunction

" Call a Slack Web API method and return the decoded response.
"   token:  the user token (xoxp-...)
"   method: the API method name, e.g. 'conversations.history'
"   params: dictionary of arguments
" Never throws: on any failure it returns {'ok': v:false, 'error': '...'}.
" The token is sent as an Authorization header through curl's stdin, so it
" never shows up in the process list, and every param is url-encoded.
function! slim#util#api(token, method, params) abort
    if empty(a:token)
        return {'ok': v:false, 'error': 'no_token'}
    endif

    let l:header_file = tempname()
    let l:config = [
        \ 'silent',
        \ 'show-error',
        \ 'request = "POST"',
        \ 'header = ' . s:curlQuote('Authorization: Bearer ' . a:token),
        \ 'dump-header = ' . s:curlQuote(l:header_file),
        \ 'write-out = "\n%{http_code}"',
        \ ]
    for [l:key, l:value] in items(a:params)
        call add(l:config, 'data-urlencode = ' . s:curlQuote(l:key . '=' . l:value))
    endfor
    call add(l:config, 'url = ' . s:curlQuote('https://slack.com/api/' . a:method))

    try
        let l:attempt = 0
        while 1
            let l:output = system('curl -K -', join(l:config, "\n") . "\n")
            if v:shell_error
                return {'ok': v:false, 'error': 'curl_failed: ' . trim(l:output)}
            endif

            let l:status = matchstr(l:output, '\d\+\s*$')
            let l:body = substitute(l:output, '\n\d\+\s*$', '', '')

            if l:status ==# '429' && l:attempt < s:max_retries
                let l:attempt += 1
                let l:headers = filereadable(l:header_file) ? readfile(l:header_file) : []
                let l:retry_line = matchstr(join(l:headers, "\n"), '\c\nretry-after:\s*\zs\d\+')
                let l:wait = empty(l:retry_line) ? 5 : str2nr(l:retry_line)
                echom 'slim: rate limited by Slack on ' . a:method . ', retrying in ' . l:wait . 's'
                execute 'sleep ' . l:wait
                continue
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
        endwhile
    finally
        call delete(l:header_file)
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

" The token for the workspace that is currently open
function! slim#util#currentToken() abort
    return get(g:id_map.slim_workspace, g:current_workspace, '')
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
