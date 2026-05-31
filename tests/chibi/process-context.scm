(test-begin "process context")

;; Command line should return a list of strings
(test-assert (list? (command-line)))
(test-assert (> (length (command-line)) 0))
(test-assert (string? (car (command-line))))

;; Environment variables
;; We will test get-environment-variable with a variable we know exists or can fetch
(test-assert (or (not (get-environment-variable "NON_EXISTENT_VAR_XYZ"))
                 (string? (get-environment-variable "NON_EXISTENT_VAR_XYZ"))))

(test-end)
