let g:data_path = expand('<sfile>:p:h:h') . '/.data'

function! slim#StartSlack()
    " Source our 'current' variables saved when quiting app
    if !filereadable(g:data_path . '/app_state.vim')
        call slim#Login()
        return
    endif

    exe 'so '.g:data_path . '/app_state.vim'
  
    if !slim#util#loadIdMap()
        call slim#Login()
        return
    endif
  
    call slim#app#init()
endfunction

function! slim#Login()
    let l:login_path = g:data_path . '/login.slima' 
    if !filereadable(l:login_path)
        call system('cp '.g:data_path . '/login_template.slima '. l:login_path)
    endif
    exe 'tabe '.g:data_path . '/login.slima'
    setlocal nowrap
    nnoremap <buffer> ~ :call slim#configure#addNewWorkspace()<CR>:w<CR>
    nnoremap <buffer> tw<CR> :call slim#configure#attemptLogin()<CR>:w<CR>
    com! W call slim#configure#saveConfigAndLoad() | :w
    exe '/Workspace'
endfunction

function slim#loadPath()
    let g:data_path = expand('<sfile>:p:h:h') . '/.data'
endfunction
