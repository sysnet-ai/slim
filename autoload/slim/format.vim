" Turn Slack messages into the lines shown in a channel (.slimv) buffer.

" Replace Slack's markup with readable text:
"   <@U123> / <@U123|name>   -> @Real Name
"   <#C123|name>             -> #name
"   <!here> <!channel>       -> @here @channel
"   <!subteam^S1|@team>      -> @team
"   <!date^...|fallback>     -> fallback
"   <https://x|label>        -> label (https://x)
"   <https://x>              -> https://x
"   &lt; &gt; &amp;         -> < > &
function! slim#format#text(text) abort
    let l:t = a:text
    let l:t = substitute(l:t, '<@\([UW][A-Z0-9]\+\)\%(|\([^>]*\)\)\=>', '\=s:userMention(submatch(1), submatch(2))', 'g')
    let l:t = substitute(l:t, '<#\([CG][A-Z0-9]\+\)\%(|\([^>]*\)\)\=>', '\=s:channelMention(submatch(1), submatch(2))', 'g')
    let l:t = substitute(l:t, '<!subteam^[A-Z0-9]\+|\([^>]*\)>', '\1', 'g')
    let l:t = substitute(l:t, '<!subteam^[A-Z0-9]\+>', '@group', 'g')
    let l:t = substitute(l:t, '<!date^[^|>]*|\([^>]*\)>', '\1', 'g')
    let l:t = substitute(l:t, '<!\(here\|channel\|everyone\)\%(|[^>]*\)\=>', '@\1', 'g')
    let l:t = substitute(l:t, '<\([^@#!|>][^|>]*\)|\([^>]*\)>', '\=s:link(submatch(1), submatch(2))', 'g')
    let l:t = substitute(l:t, '<\%(mailto:\)\=\([^@#!|>][^|>]*\)>', '\1', 'g')
    let l:t = substitute(l:t, '&lt;', '<', 'g')
    let l:t = substitute(l:t, '&gt;', '>', 'g')
    let l:t = substitute(l:t, '&amp;', '\&', 'g')
    return l:t
endfunction

" Ids of the users a message mentions (<@U123>), including in attachments
function! slim#format#mentionedUsers(message) abort
    let l:ids = []
    let l:texts = [get(a:message, 'text', '')]
    for l:attachment in get(a:message, 'attachments', [])
        call extend(l:texts, [get(l:attachment, 'pretext', ''), get(l:attachment, 'text', '')])
    endfor
    for l:text in l:texts
        call substitute(l:text, '<@\([UW][A-Z0-9]\+\)', '\=s:collect(l:ids, submatch(1))', 'g')
    endfor
    return l:ids
endfunction

function! s:collect(list, item) abort
    call add(a:list, a:item)
    return ''
endfunction

function! s:userMention(id, label) abort
    let l:name = get(g:id_map.slack_member, a:id, '')
    return '@' . (!empty(l:name) ? l:name : !empty(a:label) ? a:label : a:id)
endfunction

function! s:channelMention(id, label) abort
    if !empty(a:label)
        return '#' . a:label
    endif
    return '#' . get(g:id_map.slack_channel, a:id, a:id)
endfunction

function! s:link(url, label) abort
    let l:url = substitute(a:url, '^mailto:', '', '')
    if empty(a:label) || a:label ==# l:url || a:label ==# substitute(l:url, '^\a\+://', '', '')
        return l:url
    endif
    return a:label . ' (' . l:url . ')'
endfunction

" The lines for one message, header included. a:state carries the day of the
" last rendered message, so a separator is added when the day changes; it is
" updated in place.
function! slim#format#message(message, author, state) abort
    let l:lines = []
    let l:ts = str2nr(a:message.ts)

    let l:day = strftime('%A, %B %d %Y', l:ts)
    if l:day !=# get(a:state, 'day', '')
        call extend(l:lines, ['── ' . l:day . ' ──', ''])
        let a:state.day = l:day
    endif

    let l:author_id = get(a:message, 'user', get(a:message, 'bot_id', ''))
    " The concealed [=author thread=] lets the message's thread be found from
    " the cursor; a reply also sent to the channel points at its parent
    let l:thread = get(a:message, 'thread_ts', a:message.ts)
    call add(l:lines, a:author . ' ' . strftime('%I:%M %p', l:ts) . ' [=' . l:author_id . ' ' . l:thread . '=]')
    call add(l:lines, '-------')

    let l:body = split(slim#format#text(get(a:message, 'text', '')), '\n')
    if has_key(a:message, 'edited')
        if empty(l:body)
            let l:body = ['']
        endif
        let l:body[-1] .= ' (edited)'
    endif

    for l:attachment in get(a:message, 'attachments', [])
        call extend(l:body, s:attachmentLines(l:attachment))
    endfor
    for l:file in get(a:message, 'files', [])
        call add(l:body, '[file: ' . get(l:file, 'name', get(l:file, 'title', 'file')) . ']')
    endfor
    if get(a:message, 'reply_count', 0) > 0
        let l:count = a:message.reply_count
        call add(l:body, '↳ ' . l:count . (l:count == 1 ? ' reply' : ' replies'))
    endif

    call extend(l:lines, map(l:body, '"  " . v:val'))
    call add(l:lines, '')
    return l:lines
endfunction

" Attachments (link previews, integrations) shown as a quoted block
function! s:attachmentLines(attachment) abort
    let l:parts = []
    for l:key in ['pretext', 'author_name', 'title', 'text']
        let l:value = get(a:attachment, l:key, '')
        if !empty(l:value)
            if l:key ==# 'title' && !empty(get(a:attachment, 'title_link', ''))
                let l:value .= ' (' . a:attachment.title_link . ')'
            endif
            call extend(l:parts, split(slim#format#text(l:value), '\n'))
        endif
    endfor
    if empty(l:parts) && !empty(get(a:attachment, 'fallback', ''))
        call extend(l:parts, split(slim#format#text(a:attachment.fallback), '\n'))
    endif
    return map(l:parts, '"│ " . v:val')
endfunction
