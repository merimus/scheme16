import re
import os
import sys

def extract_begin_body(filepath):
    with open(filepath, 'r') as f:
        content = f.read()
    
    begin_match = re.search(r'\(begin\s', content)
    if not begin_match:
        raise ValueError(f"No (begin) block found in {filepath}")
    
    start_idx = begin_match.end()
    depth = 1
    end_idx = start_idx
    
    while depth > 0 and end_idx < len(content):
        char = content[end_idx]
        if char == '(':
            depth += 1
        elif char == ')':
            depth -= 1
        end_idx += 1
        
    if depth > 0:
        raise ValueError(f"Mismatched parentheses in {filepath}")
        
    return content[start_idx:end_idx-1].strip()

def parse_sexprs(text):
    sexprs = []
    idx = 0
    while idx < len(text):
        char = text[idx]
        if char.isspace():
            idx += 1
            continue
        if char == ';':
            while idx < len(text) and text[idx] != '\n':
                idx += 1
            continue
        
        if char == '(':
            start = idx
            depth = 1
            idx += 1
            in_string = False
            escape = False
            while depth > 0 and idx < len(text):
                c = text[idx]
                if in_string:
                    if escape:
                        escape = False
                    elif c == '\\':
                        escape = True
                    elif c == '"':
                        in_string = False
                else:
                    if c == ';':
                        while idx < len(text) and text[idx] != '\n':
                            idx += 1
                        idx += 1
                        continue
                    elif c == '"':
                        in_string = True
                    elif c == '(':
                        depth += 1
                    elif c == ')':
                        depth -= 1
                idx += 1
            sexprs.append(text[start:idx])
        else:
            start = idx
            if char == '"':
                idx += 1
                in_string = True
                escape = False
                while in_string and idx < len(text):
                    c = text[idx]
                    if escape:
                        escape = False
                    elif c == '\\':
                        escape = True
                    elif c == '"':
                        in_string = False
                    idx += 1
            else:
                while idx < len(text) and not text[idx].isspace() and text[idx] not in '()':
                    idx += 1
            sexprs.append(text[start:idx])
    return sexprs

def get_compile_sexprs(filepath):
    with open(filepath, 'r') as f:
        content = f.read()
    sexprs = parse_sexprs(content)
    filtered = []
    for s in sexprs:
        s_strip = s.strip()
        if s_strip.startswith('(import '):
            continue
        if s_strip.startswith('(define (append '):
            continue
        if s_strip.startswith('(define (reverse '):
            continue
        filtered.append(s_strip)
    return "\n\n".join(filtered)

def main():
    os.makedirs('build', exist_ok=True)
    
    macro_body = extract_begin_body('src/macro.scm')
    parse_body = extract_begin_body('src/parse.scm')
    simplify_body = extract_begin_body('src/simplify.scm')
    analysis_body = extract_begin_body('src/analysis.scm')
    codegen_dsl_body = extract_begin_body('src/codegen/dsl.scm')
    codegen_stackmap_body = extract_begin_body('src/codegen/stackmap.scm')
    codegen_arithmetic_body = extract_begin_body('src/codegen/arithmetic.scm')
    codegen_closure_body = extract_begin_body('src/codegen/closure.scm')
    codegen_memory_body = extract_begin_body('src/codegen/memory.scm')
    codegen_body = extract_begin_body('src/codegen.scm')
    library_body = extract_begin_body('src/scheme16/library.scm')
    with open('src/scheme/read.scm', 'r') as f:
        read_body = f.read()
    with open('src/scheme/file.scm', 'r') as f:
        file_body = f.read()
    compile_body = get_compile_sexprs('src/compile.scm')
    
    combined = f"{macro_body}\n\n{parse_body}\n\n{simplify_body}\n\n{analysis_body}\n\n{codegen_dsl_body}\n\n{codegen_stackmap_body}\n\n{codegen_arithmetic_body}\n\n{codegen_closure_body}\n\n{codegen_memory_body}\n\n{codegen_body}\n\n{library_body}\n\n{read_body}\n\n{file_body}\n\n{compile_body}"
    sexprs = parse_sexprs(combined)
    
    bindings = [
        "(list? (lambda (x) (let ((loop (lambda (loop curr) (if (null? curr) #t (if (pair? curr) (loop loop (cdr curr)) #f))))) (loop loop x))))",
        "(length (lambda (lst) (let ((loop (lambda (loop l acc) (if (null? l) acc (loop loop (cdr l) (+ acc 1)))))) (loop loop lst 0))))",
        "(map (lambda (proc lst) (let ((loop (lambda (loop l) (if (null? l) '() (cons (proc (car l)) (loop loop (cdr l))))))) (loop loop lst))))",
        "(list-ref (lambda (lst idx) (if (= idx 0) (car lst) (list-ref (cdr lst) (- idx 1)))))",
        "(memq (lambda (x lst) (let ((loop (lambda (loop l) (if (null? l) #f (if (eq? (car l) x) l (loop loop (cdr l))))))) (loop loop lst))))",
        "(member (lambda (x lst) (let ((loop (lambda (loop l) (if (null? l) #f (if (equal? (car l) x) l (loop loop (cdr l))))))) (loop loop lst))))",
        "(assoc (lambda (x lst) (let ((loop (lambda (loop l) (if (null? l) #f (if (equal? (caar l) x) (car l) (loop loop (cdr l))))))) (loop loop lst))))",
        "(append (lambda (lst1 lst2) (let ((loop (lambda (loop l) (if (null? l) lst2 (cons (car l) (loop loop (cdr l))))))) (loop loop lst1))))",
        "(for-each (lambda (proc lst) (let ((loop (lambda (loop l) (if (null? l) #t (begin (proc (car l)) (loop loop (cdr l))))))) (loop loop lst))))",
        "(string=? (lambda (s1 s2) (let ((len1 (string-length s1)) (len2 (string-length s2))) (if (= len1 len2) (let ((loop (lambda (loop i) (if (= i len1) #t (if (eq? (string-ref s1 i) (string-ref s2 i)) (loop loop (+ i 1)) #f))))) (loop loop 0)) #f))))",
        "(equal? (lambda (x y) (if (eq? x y) #t (if (pair? x) (if (pair? y) (if (equal? (car x) (car y)) (equal? (cdr x) (cdr y)) #f) #f) (if (string? x) (if (string? y) (string=? x y) #f) #f)))))",
        "(not (lambda (x) (if x #f #t)))",
        "(reverse (lambda (lst) (let ((loop (lambda (loop l acc) (if (null? l) acc (loop loop (cdr l) (cons (car l) acc)))))) (loop loop lst '()))))",
        "(caar (lambda (x) (car (car x))))",
        "(cadr (lambda (x) (car (cdr x))))",
        "(cdar (lambda (x) (cdr (car x))))",
        "(cddr (lambda (x) (cdr (cdr x))))",
        "(caaar (lambda (x) (car (car (car x)))))",
        "(caadr (lambda (x) (car (car (cdr x)))))",
        "(cadar (lambda (x) (car (cdr (car x)))))",
        "(caddr (lambda (x) (car (cdr (cdr x)))))",
        "(cdaar (lambda (x) (cdr (car (car x)))))",
        "(cdadr (lambda (x) (cdr (car (cdr x)))))",
        "(cddar (lambda (x) (cdr (cdr (car x)))))",
        "(cdddr (lambda (x) (cdr (cdr (cdr x)))))",
        "(cadddr (lambda (x) (car (cdr (cdr (cdr x))))))",
        "(cddddr (lambda (x) (cdr (cdr (cdr (cdr x))))))",
        "(exact? (lambda (x) (integer? x)))",
        "(real? (lambda (x) (or (integer? x) (flonum? x))))",
        "(flonum->string (lambda (x) \"3.14\"))",
        "(number->string (lambda (n) (cond ((= n 0) \"0\") ((< n 0) (string-append \"-\" (number->string (- 0 n)))) (else (letrec ((loop (lambda (x acc) (if (= x 0) (list->string acc) (loop (quotient x 10) (cons (integer->char (+ 48 (remainder x 10))) acc)))))) (loop n '()))))))",
        "(+ (lambda (a b) (%bin+ a b)))",
        "(- (lambda (a b) (%bin- a b)))",
        "(* (lambda (a b) (%bin* a b)))",
        "(= (lambda (a b) (%bin= a b)))",
        "(< (lambda (a b) (%bin< a b)))",
        "(> (lambda (a b) (%bin> a b)))",
        "(<= (lambda (a b) (%bin<= a b)))",
        "(>= (lambda (a b) (%bin>= a b)))",
        "(vector->list (lambda (vec) (let ((len (vector-length vec))) (letrec ((loop (lambda (i acc vec) (if (< i 0) acc (loop (- i 1) (cons (vector-ref vec i) acc) vec))))) (loop (- len 1) '() vec)))))",
        "(list->vector (lambda (lst) (let ((len (length lst))) (let ((vec (make-vector len #f))) (letrec ((loop (lambda (i curr vec) (if (null? curr) vec (begin (vector-set! vec i (car curr)) (loop (+ i 1) (cdr curr) vec)))))) (loop 0 lst vec))))))",
        "(nan? (lambda (x) (%nan? x)))",
        "(infinite? (lambda (x) (%infinite? x)))",
        "(list->string (lambda (lst) (if (null? lst) \"\" (string-append (code->string (car lst)) (list->string (cdr lst))))))",
        "(substring (lambda (str start end) (letrec ((loop (lambda (i) (if (>= i end) \"\" (string-append (code->string (string-ref-int str i)) (loop (+ i 1))))))) (loop start))))"
    ]
    body_exprs = []
    
    for s in sexprs:
        s = s.strip()
        if not s:
            continue
        if s.startswith('(define '):
            # Match (define (name args...) body...) or (define name val)
            # Let's parse the inside of (define ...)
            # We can split the define call. The first token inside is 'define'
            # The next is either a list (name args...) or a symbol name.
            # Let's use parse_sexprs on the inside of the define
            inner = parse_sexprs(s[8:-1].strip())
            target = inner[0]
            
            if target.startswith('('):
                # (name args...)
                # Target looks like (name args...)
                target_inner = parse_sexprs(target[1:-1].strip())
                name = target_inner[0]
                if len(target_inner) > 1 and target_inner[1] == '.':
                    args_str = target_inner[2]
                    body = " ".join(inner[1:])
                    if name != 'gensym':
                        bindings.append(f"({name} (lambda {args_str} {body}))")
                else:
                    args = " ".join(target_inner[1:])
                    body = " ".join(inner[1:])
                    if name != 'gensym':
                        bindings.append(f"({name} (lambda ({args}) {body}))")
            else:
                # name val
                name = target
                val = " ".join(inner[1:])
                bindings.append(f"({name} {val})")
        elif s.startswith('(define-syntax '):
            # Keep define-syntax at the very top level of the bundle!
            body_exprs.append(s)
        else:
            body_exprs.append(s)

    # Format bindings
    formatted_bindings = "\n  ".join(bindings)
    formatted_body = "\n  ".join(body_exprs)
    
    bundle = f"""(let-syntax (
  (list (syntax-rules ()
          ((list) '())
          ((list x) (cons x '()))
          ((list x y ...) (cons x (list y ...)))))
  (begin (syntax-rules ()
           ((begin expr)
            expr)
           ((begin expr1 expr2 ...)
            (let ((_ expr1))
              (begin expr2 ...)))))
  (cond (syntax-rules (else)
          ((cond (else result1 result2 ...))
           (let () result1 result2 ...))
          ((cond (test result1 result2 ...))
            (if test (let () result1 result2 ...) #f))
          ((cond (test result1 result2 ...) clause1 clause2 ...)
           (if test
               (let () result1 result2 ...)
               (cond clause1 clause2 ...)))))
  (and (syntax-rules ()
         ((and) #t)
         ((and x) x)
         ((and x y ...) (if x (and y ...) #f))))
  (or (syntax-rules ()
        ((or) #f)
        ((or x) x)
        ((or x y ...) (let ((val x))
                        (if val val (or y ...))))))
  (let* (syntax-rules ()
          ((let* () body1 body2 ...)
           (let () body1 body2 ...))
          ((let* ((var1 val1) (var2 val2) ...) body1 body2 ...)
           (let ((var1 val1))
             (let* ((var2 val2) ...) body1 body2 ...)))))
  (guard (syntax-rules (else)
           ((guard (var (else result1 result2 ...)) body1 body2 ...)
            (call/cc
              (lambda (escape)
                (with-exception-handler
                  (lambda (var)
                    (escape (let () result1 result2 ...)))
                  (lambda ()
                    body1 body2 ...)))))
           ((guard (var clause1 clause2 ... (else result1 result2 ...)) body1 body2 ...)
            (call/cc
              (lambda (escape)
                (with-exception-handler
                  (lambda (var)
                    (escape (cond clause1 clause2 ... (else (let () result1 result2 ...)))))
                  (lambda ()
                    body1 body2 ...)))))
           ((guard (var clause1 clause2 ...) body1 body2 ...)
            (call/cc
              (lambda (escape)
                (with-exception-handler
                  (lambda (var)
                    (let ((fallback (call/cc
                                      (lambda (k)
                                        (escape (cond clause1 clause2 ... (else (k #f))))))))
                      (raise var)))
                  (lambda ()
                    body1 body2 ...)))))))
)
  (letrec (
    {formatted_bindings}
  )
    {formatted_body}
  )
)"""

    with open('build/compiler-bundle.scm', 'w') as f:
        f.write(bundle)
    print("Successfully bundled compiler into build/compiler-bundle.scm using letrec.")

if __name__ == '__main__':
    main()
