let s:groups = {}

function! s:new(...) abort
  let options = extend({
        \ 'on_close_fail': v:null,
        \}, get(a:000, 0, {})
        \)
  let hash = sha256(reltimestr(reltime()))
  let s:groups[hash] = {
        \ 'add': function('s:_group_add'),
        \ 'close': function('s:_group_close'),
        \}
  let s:groups[hash].__hash = hash
  let s:groups[hash].__tabnr = v:null
  let s:groups[hash].__members = []
  let s:groups[hash].__on_close_fail = options.on_close_fail
  let s:groups[hash].__closing = 0
  let s:groups[hash].__timer = v:null
  return s:groups[hash]
endfunction

function! s:_group_add(...) abort dict
  let options = extend({
        \ 'keep': 0,
        \ 'expr': '%',
        \}, get(a:000, 0, {})
        \)
  let bufnr = bufnr(options.expr)
  let winid = bufwinid(options.expr)
  let tabnr = tabpagenr()
  if self.__tabnr is# v:null
    let self.__tabnr = tabnr
  elseif tabnr != self.__tabnr
    throw printf(
          \ 'vital: Vim.Buffer.Group: %s',
          \ 'A buffer on a different tabpage cannot be added.'
          \)
  endif
  call add(self.__members, {
        \ 'bufnr': bufnr,
        \ 'winid': winid,
        \ 'options': options,
        \})
  execute printf('augroup vital_vim_buffer_group_%s', self.__hash)
  execute printf('autocmd! * <buffer=%d>', bufnr)
  execute printf('autocmd WinLeave <buffer=%d> call s:_on_WinLeave(''%s'')', bufnr, self.__hash)
  execute 'augroup END'
endfunction

function! s:_group_close() abort dict
  " The pending timer closes the members, see below
  if self.__timer isnot# v:null
    return
  endif
  " Recent Vim locks the layout while a window is being closed, and it fires
  " WinEnter during that time. Try again once the window has been closed.
  if !s:_close_members(self)
    let group = self
    let self.__timer = timer_start(0, { -> s:_on_timer(group) })
  endif
endfunction

" Return 0 if Vim has refused to close a member although it is not the last window
function! s:_close_members(group) abort
  " Closing a member may fire WinEnter, which calls this function again
  if a:group.__closing
    return 1
  endif
  let a:group.__closing = 1
  try
    for member in a:group.__members
      if member.options.keep
        continue
      endif
      let winnr = win_id2win(member.winid)
      if winnr == 0 || getbufvar(member.bufnr, '&modified') || bufwinid(member.bufnr) != member.winid
        continue
      endif
      let is_last = 0
      try
        execute printf('%dclose', winnr)
      catch /^Vim\%((\a\+)\)\=:E444/
        " E444: Cannot close last window may thrown but ignore that
        " Vim.Buffer.Group should NOT close the last window so ignore
        " this exception silently.
        let is_last = 1
        if a:group.__on_close_fail isnot# v:null
          call call(a:group.__on_close_fail, [winnr, member], a:group)
        endif
      catch /^Vim\%((\a\+)\)\=:E1312/
        " E1312: Not allowed to change the window layout in this autocmd
      endtry
      " Do not rely on E1312, it is not thrown while :silent! is in effect
      if !is_last && win_id2win(member.winid) != 0
        return 0
      endif
    endfor
  finally
    let a:group.__closing = 0
  endtry
  return 1
endfunction

function! s:_on_timer(group) abort
  let a:group.__timer = v:null
  " The current tabpage may have changed while waiting for the timer, but the
  " members are found only from the tabpage they belong to.
  let tabnrs = map(copy(a:group.__members), { _, v -> win_id2tabwin(v.winid)[0] })
  call filter(tabnrs, { _, v -> v != 0 })
  if empty(tabnrs) || tabnrs[0] == tabpagenr()
    call s:_close_members(a:group)
    return
  endif
  let winid = win_getid()
  let last_tabnr = tabpagenr('#')
  let last_winid = win_getid(tabpagewinnr(last_tabnr), last_tabnr)
  execute 'noautocmd tabnext' tabnrs[0]
  try
    call s:_close_members(a:group)
  finally
    " Visit the last accessed tabpage as well to keep it for g<Tab>
    noautocmd call win_gotoid(last_winid)
    noautocmd call win_gotoid(winid)
  endtry
endfunction


function! s:_on_WinLeave(hash) abort
  execute 'augroup vital_vim_buffer_group_temporal_' . a:hash
  execute 'autocmd! *'
  execute printf(
        \ 'autocmd WinEnter * nested call s:_on_WinEnter(''%s'', %d)',
        \ a:hash, winnr('$'),
        \)
  execute 'augroup END'
endfunction

function! s:_on_WinEnter(hash, nwin) abort
  execute 'augroup vital_vim_buffer_group_temporal_' . a:hash
  execute 'autocmd! *'
  execute 'augroup END'
  if winnr('$') < a:nwin
    call s:groups[a:hash].close()
  endif
endfunction
