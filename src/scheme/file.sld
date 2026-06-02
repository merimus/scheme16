(define-library (scheme file)
  (export call-with-input-file
          call-with-output-file
          with-input-from-file
          with-output-to-file
          file-exists?
          delete-file
          read-file)
  (import (scheme base)
          (scheme read))
  (include "file.scm"))
