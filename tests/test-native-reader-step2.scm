(import (scheme base) (scheme read))

(let ((port (open-input-file "tests/step2-input.txt")))
  (if port
      (begin
        (display (read port)) (display "\n")
        (display (read port)) (display "\n")
        (display (read port)) (display "\n")
        (display (char->integer (read port))) (display "\n")
        (display (char->integer (read port))) (display "\n")
        (display (char->integer (read port))) (display "\n")
        (close-port port))
      (display "Error: Could not open file\n")))
