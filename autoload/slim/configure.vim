
" ------------------------------
" Public Functions
" ------------------------------

function! slim#configure#attemptLogin()
    let l:data = s:parseLoginFile()
    for [l:key, l:token] in items(l:data)
        let l:response = s:loadWorkspaceConfigs('test', l:token, l:key)
        if l:response !=# 'Success'
            echohl ErrorMsg | echom 'slim: workspace ' . l:key . ' failed: ' . l:response | echohl None
        endif
        exe '/'. l:token
        exe 'normal! 0dtWI        '.(l:response ==# 'Success' ? '✓ ' : 'x ')
    endfor
endfunction

" Add a new workspace to the login.slima file
function! slim#configure#addNewWorkspace()
    execute '/Workspace'
    exe 'normal! GN0f:hvT "ny'
    " TODO: Check if n is a number or a string
    exe 'normal! oWorkspace '.(@n[-1:]+1).' <leader>'.(@n[-1:]+1).': '
endfunction

function! slim#configure#saveConfigAndLoad()
    let l:data = s:parseLoginFile()
    if !isdirectory(g:data_path.'/workspaces')
        call mkdir(g:data_path.'/workspaces',"p")
    endif
    call writefile([''], g:data_path.'/workspaces/workspace.slimc')
    for [l:key, l:token] in items(l:data)
        let l:response = s:loadWorkspaceConfigs('', l:token, l:key)
        if l:response !=# 'Success'
            echohl ErrorMsg | echom 'slim: workspace ' . l:key . ' failed: ' . l:response | echohl None
        endif
        if !filereadable(g:data_path.'/app_state.vim')
            call writefile([':let g:current_workspace=""',':let g:current_workspace_channel=""'], g:data_path.'/app_state.vim')
        endif
        exe '/'. l:token
        exe 'normal! I'.(l:response ==# 'Success' ? 'W ' : 'X ')
        let g:id_map = {}
    endfor
endfunction

" ------------------------------
" Private Functions
" ------------------------------

" Read in the users login.slima and return the workspaces with their mapping
" returns { mapping1: token1, mapping2: token2 }
function! s:parseLoginFile()
    let l:file_lines = readfile(g:data_path . '/login.slima')
    let l:data = {}
    let l:pattern = 'Workspace\s.*\s\(.*\):\s\(.*\)'
    for l:line in l:file_lines
        let l:matches = matchlist(l:line, l:pattern)
        if len(l:matches) > 0
            if !empty(l:matches[1]) && !empty(l:matches[2])
                let l:data[l:matches[1]] = l:matches[2]
            endif
        endif
    endfor
    return l:data
endfunction

" Each request below takes:
"    'env': string ['test' only checks the token works, '' writes to config files]
"    'workspace_token': string
" and returns {'ok': 1, ...} or {'ok': 0, 'error': '...'}

" Request the workspace's name and register it in workspace.slimc
function! s:requestWorkspaceInfo(env, workspace_token, mapping) abort
    let l:response = slim#util#api(a:workspace_token, 'team.info', {})
    if !get(l:response, 'ok', v:false)
        return {'ok': 0, 'error': 'team.info: ' . slim#util#errorText(l:response)}
    endif
    if a:env ==# 'test'
        return {'ok': 1}
    endif

    let l:name = l:response.team.name
    let g:current_workspace = l:name
    call mkdir(g:data_path . '/workspaces/' . l:name . '/channels', 'p')

    let l:lines = ['', a:mapping . ' [ ' . l:name . ' ] [=' . a:workspace_token . '=]']
    call writefile(l:lines, g:data_path . '/workspaces/workspace.slimc', 'a')
    return {'ok': 1, 'name': l:name}
endfunction

" Request the workspace's members and write them to member.slimc
function! s:requestWorkspaceMembers(env, workspace_token, workspace_name) abort
    if a:env ==# 'test'
        let l:response = slim#util#api(a:workspace_token, 'users.list', {'limit': 1})
    else
        let l:response = slim#util#apiPaged(a:workspace_token, 'users.list', {}, 'members')
    endif
    if !get(l:response, 'ok', v:false)
        return {'ok': 0, 'error': 'users.list: ' . slim#util#errorText(l:response)}
    endif
    if a:env ==# 'test'
        return {'ok': 1}
    endif

    let l:lines = ['Users', '']
    for l:member in l:response.members
        let l:name = get(l:member, 'real_name', '')
        if empty(l:name)
            let l:name = l:member.name
        endif
        call add(l:lines, l:name . ' [=' . l:member.id . '=]')
    endfor
    call writefile(l:lines, g:data_path . '/workspaces/' . a:workspace_name . '/member.slimc')
    return {'ok': 1}
endfunction

" Request the conversations the user is a member of and write them to channel.slimc
function! s:requestConversations(env, workspace_token) abort
    let l:params = {
        \ 'types': 'public_channel,private_channel,mpim,im',
        \ 'exclude_archived': 'true',
        \ }
    if a:env ==# 'test'
        let l:response = slim#util#api(a:workspace_token, 'users.conversations', extend(l:params, {'limit': 1}))
    else
        let l:response = slim#util#apiPaged(a:workspace_token, 'users.conversations', l:params, 'channels')
    endif
    if !get(l:response, 'ok', v:false)
        return {'ok': 0, 'error': 'users.conversations: ' . slim#util#errorText(l:response)}
    endif
    if a:env ==# 'test'
        return {'ok': 1}
    endif
    if !has_key(g:id_map.slack_workspace, a:workspace_token)
        return {'ok': 0, 'error': 'workspace was not registered'}
    endif

    let l:lines = {'channels': ['Channels', ''], 'dms': ['Direct Messages', '']}
    for l:convo in l:response.channels
        if get(l:convo, 'is_im', v:false)
            if get(l:convo, 'is_user_deleted', v:false)
                continue
            endif
            let l:name = get(g:id_map.slack_member, l:convo.user, l:convo.user)
            call add(l:lines.dms, '@ ' . l:name . ' [=' . l:convo.id . '=]')
        elseif get(l:convo, 'is_mpim', v:false)
            " mpdm-alice--bob--carol-1 -> alice, bob, carol
            let l:name = substitute(l:convo.name, '^mpdm-\|-\d\+$', '', 'g')
            let l:name = substitute(l:name, '--', ', ', 'g')
            call add(l:lines.dms, '@ ' . l:name . ' [=' . l:convo.id . '=]')
        else
            let l:prefix = get(l:convo, 'is_private', v:false) ? '🔒 ' : '# '
            call add(l:lines.channels, l:prefix . l:convo.name . ' [=' . l:convo.id . '=]')
        endif
    endfor

    let l:write_lines = l:lines.channels + ['', ''] + l:lines.dms
    let l:file_path = g:data_path
        \ . '/workspaces/'
        \ . get(g:id_map.slack_workspace, a:workspace_token)
        \ . '/channel.slimc'
    call writefile(l:write_lines, l:file_path)
    return {'ok': 1}
endfunction

" Request all the required information from slack to create our configuration files
" and save them to their paths. Returns 'Success' or an error description.
function! s:loadWorkspaceConfigs(env, workspace_token, mapping) abort
    let l:workspace = s:requestWorkspaceInfo(a:env, a:workspace_token, a:mapping)
    if !l:workspace.ok
        return l:workspace.error
    endif

    let l:members = s:requestWorkspaceMembers(a:env, a:workspace_token, get(l:workspace, 'name', ''))
    if !l:members.ok
        return l:members.error
    endif

    if a:env !=# 'test'
        " Conversations reference member ids, so load the members we just wrote
        call slim#util#loadIdMap()
    endif
    let l:conversations = s:requestConversations(a:env, a:workspace_token)
    if !l:conversations.ok
        return l:conversations.error
    endif
    return 'Success'
endfunction
