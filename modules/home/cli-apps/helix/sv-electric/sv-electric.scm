;; sv-electric: indentation for SystemVerilog that survives half-written code.
;;
;; Helix indents through tree-sitter queries, but while you type top to
;; bottom the code is never complete: `always_ff ... begin` has no `end` yet,
;; the parser reports an ERROR node and Helix gives up. So this plugin reads
;; the text instead, the way vim's verilog indent does:
;;
;;  * Enter, o, O: find the innermost block or bracket still open above the
;;    cursor (`begin`, `case`, `module`, `fork`, `(`, `{`, ...) and indent one
;;    unit past the line it starts on. After a dangling `if (...)`, `else` or
;;    `always_ff @(...)` without `begin`, indent one unit past that line.
;;  * Typing a closer as the first word of a line (`end`, `endcase`, `join`,
;;    `endmodule`, ... or `)` `]` `}`) moves the line to its opener's level.
;;    If the word keeps going and turns out to be `end_flag`, the line moves
;;    back.

(require "helix/editor.scm")
(require "helix/static.scm")
(require-builtin helix/core/text) ; rope->line, rope-line->char, rope-len-lines

(provide sv-electric-languages
         sv-electric-set-default-unit!)

;; Languages the hooks act on (Helix language names).
(define sv-electric-languages (hashset "systemverilog" "verilog"))

;; Indent unit used when a file has no indented lines to learn it from.
(define *default-unit* "    ")
(define (sv-electric-set-default-unit! s) (set! *default-unit* s))

;; ---------------------------------------------------------------- keywords

(define *closers*
  (hashset "end" "endcase" "endmodule" "endinterface" "endpackage" "endprogram"
           "endclass" "endchecker" "endconfig" "endprimitive" "endtable"
           "endfunction" "endtask" "endgenerate" "endgroup" "endproperty"
           "endsequence" "endclocking" "endspecify"
           "join" "join_any" "join_none"
           ")" "]" "}"))

(define *openers*
  (hashset "begin" "case" "casex" "casez" "randcase"
           "module" "macromodule" "interface" "package" "program" "class"
           "checker" "config" "primitive" "table"
           "function" "task" "fork" "generate" "covergroup" "property"
           "sequence" "clocking" "specify"
           "(" "[" "{"))

;; An opener right after one of these words does not open a block:
;; `wait fork`, `assert property (...)`, `typedef class foo;`, ...
(define *not-opening-after*
  (hash "fork" (hashset "wait" "disable")
        "property" (hashset "assert" "assume" "cover" "restrict" "expect" "not")
        "sequence" (hashset "cover" "expect")
        "class" (hashset "typedef" "interface")
        "interface" (hashset "virtual")
        "function" (hashset "extern" "pure" "virtual-pure" "import" "export")
        "task" (hashset "extern" "pure" "virtual-pure" "import" "export")
        "module" (hashset "extern")))

;; A line whose code starts with one of these and doesn't end in `;` or open
;; a block expects its single statement on the next line, one unit in.
(define *dangling-heads*
  (hashset "if" "else" "for" "foreach" "while" "repeat" "forever"
           "always" "always_ff" "always_comb" "always_latch" "initial" "final"))

;; ---------------------------------------------------------------- text bits

;; [A-Za-z0-9_$]. Steel has no char-alphabetic?, so compare code points.
(define (word-char? c)
  (let ([n (char->integer c)])
    (or (and (>= n 97) (<= n 122))
        (and (>= n 65) (<= n 90))
        (and (>= n 48) (<= n 57))
        (= n 95) (= n 36))))

(define (bracket? c)
  (or (equal? c #\() (equal? c #\)) (equal? c #\[) (equal? c #\])
      (equal? c #\{) (equal? c #\})))

(define (blank-char? c) (or (equal? c #\space) (equal? c #\tab)))

(define (leading-ws line)
  (let loop ([cs (string->list line)] [acc '()])
    (if (and (pair? cs) (blank-char? (car cs)))
        (loop (cdr cs) (cons (car cs) acc))
        (list->string (reverse acc)))))

(define (line-string rope idx)
  (trim-end-matches (trim-end-matches (rope->string (rope->line rope idx)) "\n") "\r"))

;; Tokens of one line, left to right: words and single bracket characters.
;; Skips "strings", // comments, /* comments */ within the line, and words
;; glued to ` . or :: (macro calls, .port(...), pkg::name). A preprocessor
;; line (`ifdef, `define ...) gives no tokens at all.
(define (tokens-of line)
  (let loop ([cs (string->list line)] [cur '()] [skip #f] [p1 #\space] [p2 #\space]
             [in-str #f] [in-cmt #f] [out '()] [first #t])
    (define (flush)
      (if (or (null? cur) skip) out (cons (list->string (reverse cur)) out)))
    (cond
      [(null? cs) (reverse (flush))]
      [in-cmt
       (if (and (equal? (car cs) #\*) (pair? (cdr cs)) (equal? (cadr cs) #\/))
           (loop (cddr cs) '() #f #\space #\space #f #f out #f)
           (loop (cdr cs) '() #f p1 p2 #f #t out #f))]
      [in-str
       (cond [(equal? (car cs) #\\)
              (loop (if (pair? (cdr cs)) (cddr cs) '()) '() #f p1 p2 #t #f out #f)]
             [(equal? (car cs) #\") (loop (cdr cs) '() #f #\" p1 #f #f out #f)]
             [else (loop (cdr cs) '() #f p1 p2 #t #f out #f)])]
      ;; a line whose first non-blank char is ` is a preprocessor directive
      [(and first (equal? (car cs) #\`) (null? cur) (null? out))
       '()]
      [(and first (blank-char? (car cs)))
       (loop (cdr cs) cur skip p1 p2 #f #f out #t)]
      [(and (equal? (car cs) #\/) (pair? (cdr cs)) (equal? (cadr cs) #\/))
       (reverse (flush))]
      [(and (equal? (car cs) #\/) (pair? (cdr cs)) (equal? (cadr cs) #\*))
       (loop (cddr cs) '() #f #\space #\space #f #t (flush) #f)]
      [(equal? (car cs) #\")
       (loop (cdr cs) '() #f #\" p1 #t #f (flush) #f)]
      [(word-char? (car cs))
       (if (null? cur)
           (loop (cdr cs) (list (car cs))
                 (or (equal? p1 #\`) (equal? p1 #\.) (and (equal? p1 #\:) (equal? p2 #\:)))
                 (car cs) p1 #f #f out #f)
           (loop (cdr cs) (cons (car cs) cur) skip (car cs) p1 #f #f out #f))]
      [(bracket? (car cs))
       (loop (cdr cs) '() #f (car cs) p1 #f #f (cons (list->string (list (car cs))) (flush)) #f)]
      [else (loop (cdr cs) '() #f (car cs) p1 #f #f (flush) #f)])))

;; ---------------------------------------------------------------- structure

;; Is `tok` (with `before` the token to its left) an opener / closer?
(define (opens? tok before)
  (and (hashset-contains? *openers* tok)
       (let ([blocked (hash-try-get *not-opening-after* tok)])
         (not (and blocked (hashset-contains? blocked before))))))

(define (closes? tok) (hashset-contains? *closers* tok))

;; `pure virtual function` has no body: fold "pure virtual" into one marker.
(define (normalize toks)
  (let loop ([ts toks] [out '()])
    (cond [(null? ts) (reverse out)]
          [(and (equal? (car ts) "virtual") (pair? out) (equal? (car out) "pure"))
           (loop (cdr ts) (cons "virtual-pure" (cdr out)))]
          [else (loop (cdr ts) (cons (car ts) out))])))

;; Walk one line's tokens right to left with the running depth. Returns
;; 'found if an opener is left unmatched at depth 0, else the new depth.
(define (scan-tokens toks depth)
  (let loop ([ts (reverse (normalize toks))] [depth depth])
    (if (null? ts)
        depth
        (let ([t (car ts)] [before (if (null? (cdr ts)) "" (cadr ts))])
          (cond
            [(closes? t) (loop (cdr ts) (+ depth 1))]
            [(opens? t before) (if (= depth 0) 'found (loop (cdr ts) (- depth 1)))]
            [else (loop (cdr ts) depth)])))))

;; Tokens of every line above `line-idx`, nearest first, knowing about
;; /* comments */ that span lines. We walk upward, so a line holding `*/`
;; without an earlier `/*` means everything above is comment until `/*`.
(define (code-above rope line-idx)
  (let loop ([i (- line-idx 1)] [in-cmt #f] [budget 5000])
    (cond
      [(or (< i 0) (= budget 0)) '()]
      [else
       (let* ([line (line-string rope i)]
              [toks (block-comment-aware line in-cmt)])
         (cons (cons i (car toks))
               (lambda () (loop (- i 1) (cdr toks) (- budget 1)))))])))

;; Returns (tokens . in-comment-above?). Going upward: if we are inside a
;; comment, only the part before the line's last `/*` is code.
(define (block-comment-aware line in-cmt)
  (let* ([open-at (last-index-of line "/*")]
         [close-at (last-index-of line "*/")])
    (cond
      [in-cmt
       (if open-at
           (cons (tokens-of (substring line 0 open-at)) #f)
           (cons '() #t))]
      ;; `*/` with no `/*` before it on this line: comment continues above
      [(and close-at (or (not open-at) (< close-at open-at)))
       (cons (tokens-of (substring line (+ close-at 2) (string-length line)))
             (not (and open-at (< open-at close-at))))]
      [else (cons (tokens-of line) #f)])))

(define (last-index-of s pat)
  (let ([n (string-length s)] [m (string-length pat)])
    (let loop ([i (- n m)])
      (cond [(< i 0) #f]
            [(equal? (substring s i (+ i m)) pat) i]
            [else (loop (- i 1))]))))

;; Line index of the innermost block or bracket still open above `line-idx`,
;; or #f at top level.
(define (enclosing-line rope line-idx)
  (let loop ([stream (code-above rope line-idx)] [depth 0])
    (if (null? stream)
        #f
        (let* ([entry (car stream)]
               [r (scan-tokens (cdr entry) depth)])
          (if (equal? r 'found)
              (car entry)
              (loop ((cdr stream)) r))))))

;; Nearest line above with code on it: (index . tokens) or #f.
(define (code-line-above rope line-idx)
  (let loop ([stream (code-above rope line-idx)])
    (cond [(null? stream) #f]
          [(pair? (cdr (car stream))) (car stream)]
          [else (loop ((cdr stream)))])))

(define (last-of xs) (if (null? (cdr xs)) (car xs) (last-of (cdr xs))))

;; Does this line stop right where a single statement should follow?
;; `if (x)`, `end else`, `always_comb` -- but not `if (x) y = 1;`.
(define (dangling? rope idx toks)
  (and (or (hashset-contains? *dangling-heads* (car toks))
           (equal? (last-of toks) "else"))
       (not (equal? (scan-tokens toks 0) 'found))
       (not (ends-with-semicolon? (line-string rope idx)))))

(define (ends-with-semicolon? line)
  (let* ([cut (first-index-of line "//")]
         [code (trim (if cut (substring line 0 cut) line))]
         [n (string-length code)])
    (and (> n 0) (equal? (substring code (- n 1) n) ";"))))

(define (first-index-of s pat)
  (let ([n (string-length s)] [m (string-length pat)])
    (let loop ([i 0])
      (cond [(> (+ i m) n) #f]
            [(equal? (substring s i (+ i m)) pat) i]
            [else (loop (+ i 1))]))))

;; ---------------------------------------------------------------- indent unit

;; Learn the unit from the file: the most common step between a line and the
;; next more-indented one, over the first 400 lines. Tabs win if seen.
(define (doc-unit rope)
  (let ([n (min 400 (rope-len-lines rope))])
    (let loop ([i 0] [prev #f] [c2 0] [c4 0] [c8 0] [tabs 0])
      (if (>= i n)
          (cond [(> tabs 0) "\t"]
                [(and (= c2 0) (= c4 0) (= c8 0)) *default-unit*]
                [(and (>= c4 c2) (>= c4 c8)) "    "]
                [(>= c2 c8) "  "]
                [else "        "])
          (let* ([line (line-string rope i)]
                 [t (trim line)])
            (if (equal? t "")
                (loop (+ i 1) prev c2 c4 c8 tabs)
                (let* ([ws (leading-ws line)]
                       [w (string-length ws)]
                       [step (if prev (- w prev) 0)]
                       [tab (and (> w 0) (equal? (substring ws 0 1) "\t"))])
                  (loop (+ i 1) w
                        (if (= step 2) (+ c2 1) c2)
                        (if (= step 4) (+ c4 1) c4)
                        (if (= step 8) (+ c8 1) c8)
                        (if tab (+ tabs 1) tabs)))))))))

;; ---------------------------------------------------------------- editing

;; Replace the leading whitespace of `line-idx` with `new-ws`, keeping the
;; cursor on the same character.
(define (set-line-indent! rope line-idx old-ws new-ws)
  (let* ([start (rope-line->char rope line-idx)]
         [line (line-string rope line-idx)]
         [rest (substring line (string-length old-ws) (string-length line))]
         [r (selection->primary-range (current-selection-object))]
         ;; insert mode: the cursor is the lower end of a 1-wide range
         [col (- (min (range-anchor r) (range-head r)) start)]
         [new-col (max (string-length new-ws)
                       (+ col (- (string-length new-ws) (string-length old-ws))))])
    (if (equal? line "")
        ;; nothing to select on an empty line: type the indent in
        (insert_string new-ws)
        (begin
          (set-current-selection-object!
            (range->selection (range start (+ start (string-length line)))))
          (replace-selection-with (string-append new-ws rest))))
    ;; put the cursor back, checked against the document as it is now
    (let* ([len (rope-len-chars (current-rope))]
           [pos (min (+ start new-col) len)])
      (set-current-selection-object!
        (range->selection (if (< pos len) (range (+ pos 1) pos) (range pos pos)))))))

;; Where a line whose first token is a closer belongs.
(define (closer-indent rope idx)
  (let ([o (enclosing-line rope idx)])
    (if o (leading-ws (line-string rope o)) "")))

;; Where a fresh line at `idx` belongs.
(define (new-line-indent rope idx)
  (let* ([toks (tokens-of (line-string rope idx))])
    (if (and (pair? toks) (closes? (car toks)))
        (closer-indent rope idx)
        (let* ([unit (doc-unit rope)]
               [o (enclosing-line rope idx)]
               [above (code-line-above rope idx)])
          (cond
            ;; `if (x)` <Enter>: the statement goes one in from the `if`
            [(and above (not (equal? (car above) o))
                  (dangling? rope (car above) (cdr above)))
             (string-append (leading-ws (line-string rope (car above))) unit)]
            [o (string-append (leading-ws (line-string rope o)) unit)]
            [else ""])))))

;; Is the start of line `idx` inside a /* block comment */? Look upward for
;; the nearest line with a /* or */ and see which came last.
(define (in-block-comment? rope idx)
  (let loop ([i (- idx 1)] [budget 500])
    (if (or (< i 0) (= budget 0))
        #f
        (let* ([line (line-string rope i)]
               [o (last-index-of line "/*")]
               [c (last-index-of line "*/")])
          (cond [(and o (or (not c) (< c o))) #t]
                [c #f]
                [else (loop (- i 1) (- budget 1))])))))

(define (sv-doc?)
  (let ([lang (editor-document->language (editor->doc-id (editor-focus)))])
    (and lang (hashset-contains? sv-electric-languages lang))))

(define (current-rope) (editor->text (editor->doc-id (editor-focus))))

;; The line we last moved, so a false alarm (`end_flag`) can be undone:
;; (doc-id line-idx original-ws) or #f.
(define *moved* #f)

;; Compiler directives sit in column 0, as verible-verilog-format puts them.
;; Macro calls (`uvm_info, `MY_MACRO) are left where they are.
(define *directives*
  (hashset "ifdef" "ifndef" "elsif" "else" "endif" "define" "undef"
           "undefineall" "include" "timescale" "default_nettype" "resetall"
           "celldefine" "endcelldefine" "pragma" "line" "begin_keywords"
           "end_keywords" "unconnected_drive" "nounconnected_drive"))

(define (directive-line? line)
  (let ([cs (string->list (trim line))])
    (and (pair? cs) (equal? (car cs) #\`)
         (let loop ([cs (cdr cs)] [acc '()])
           (if (and (pair? cs) (word-char? (car cs)))
               (loop (cdr cs) (cons (car cs) acc))
               (hashset-contains? *directives* (list->string (reverse acc))))))))

;; Indentation a line should snap to as it is typed, or #f to leave it.
;; The cheap test on the line itself comes first: this runs on every key.
(define (electric-target rope idx line)
  (let* ([toks (tokens-of line)]
         [kind (cond [(directive-line? line) 'directive]
                     [(and (pair? toks) (closes? (car toks))) 'closer]
                     [else #f])])
    (cond [(not kind) #f]
          [(in-block-comment? rope idx) #f]   ; prose like "end of frame"
          [(equal? kind 'directive) ""]
          [else (closer-indent rope idx)])))

(define (on-char ch)
  (when (sv-doc?)
    (let* ([doc (editor->doc-id (editor-focus))]
           [rope (editor->text doc)]
           [idx (get-current-line-number)]
           [line (line-string rope idx)]
           [ws (leading-ws line)]
           [target (electric-target rope idx line)]
           [same-line (and *moved* (equal? (car *moved*) doc) (= (cadr *moved*) idx))])
      (cond
        [target
         (unless (equal? target ws)
           (unless same-line (set! *moved* (list doc idx ws)))
           (set-line-indent! rope idx ws target))]
        ;; kept typing past `end` into `end_flag`: put the line back
        [(and same-line (not (string-contains? (trim line) " ")))
         (let ([orig (caddr *moved*)])
           (set! *moved* #f)
           (unless (equal? orig ws) (set-line-indent! rope idx ws orig)))]
        [(and *moved* (not same-line)) (set! *moved* #f)]
        [else void]))))

(define *newline-commands* (hashset "insert_newline" "open_below" "open_above"))

(define (on-command name)
  (when (and (hashset-contains? *newline-commands* name) (sv-doc?)
             (not (in-block-comment? (current-rope) (get-current-line-number))))
    (set! *moved* #f)
    (let* ([rope (current-rope)]
           [idx (get-current-line-number)]
           [line (line-string rope idx)]
           [ws (leading-ws line)]
           [target (new-line-indent rope idx)])
      (unless (equal? ws target)
        (set-line-indent! rope idx ws target)))))

(register-hook 'post-insert-char on-char)
(register-hook 'post-command on-command)
