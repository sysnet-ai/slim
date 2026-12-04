
setlocal autoread
setlocal noswapfile
setlocal concealcursor=nc
setlocal statusline=%{slim#app#channelTitle()}
setlocal conceallevel=3

syntax region NameTag start=/^\w/ end=/\ze\d/
syntax region SlimId start=/\[=/ end=/=\]/ conceal

" :syntax keyword Todo    TODO    contained
" :syntax match   Comment "//.*"  contains=Todo

syntax region CodeBlock start=/```/ end=/```/
syntax match InlineCode /`\zs.*\ze`/

syntax match SlimDay /^── .* ──$/
syntax match SlimThread /^\s\+↳ .*/
syntax match SlimAttachment /^\s\+│.*/

highlight default link SlimDay Title
highlight default link SlimThread Comment
highlight default link SlimAttachment Comment
highlight InlineCode ctermfg=red
highlight NameTag cterm=bold
highlight CodeBlock cterm=bold
