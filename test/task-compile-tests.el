;;; task-compile-tests.el --- Tests for task-compile  -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(add-to-list 'load-path
             (expand-file-name ".."
                               (file-name-directory (or load-file-name
                                                        buffer-file-name))))

(require 'task-compile)

(defconst task-compile-test--root
  (file-name-directory (or load-file-name buffer-file-name)))

(defconst task-compile-test--fixture-dir
  (expand-file-name "fixtures/project" task-compile-test--root))

(defconst task-compile-test--fixture-file
  (expand-file-name "subdir/foo.txt" task-compile-test--fixture-dir))

(defmacro task-compile-test-with-fixture-buffer (&rest body)
  "Run BODY in a temporary buffer visiting the fixture project."
  (declare (indent 0) (debug t))
  `(with-temp-buffer
     (setq buffer-file-name task-compile-test--fixture-file)
     ,@body))

(defun task-compile-test--fixture (name)
  "Return fixture path NAME inside the sample project."
  (expand-file-name name task-compile-test--fixture-dir))

(ert-deftest task-compile-discover-files ()
  (task-compile-test-with-fixture-buffer
    (let ((task-compile-home-directory task-compile-test--fixture-dir))
      (should (equal (task-compile--discover-files)
                     (mapcar #'task-compile-test--fixture
                             '("Makefile" "Taskfile.yml" "Justfile")))))))

(ert-deftest task-compile-discover-files-respects-runner-preference ()
  (task-compile-test-with-fixture-buffer
    (let ((task-compile-home-directory task-compile-test--fixture-dir)
          (task-compile-runner-preference '("just" "make")))
      (should (equal (task-compile--discover-files)
                     (mapcar #'task-compile-test--fixture
                             '("Justfile" "Makefile")))))))

(ert-deftest task-compile-target-sort ()
  (should (equal (task-compile--target-sort
                  '("build" "[cancel]" "test" "[done]" "[edit]"))
                 '("[done]" "[edit]" "[cancel]" "build" "test"))))

(ert-deftest task-compile-remaining-targets ()
  (should (equal (task-compile--remaining-targets
                  '("build" "test" "clean")
                  '("test"))
                 '("build" "clean"))))

(ert-deftest task-compile-hidden-special-actions ()
  (let ((task-compile-list-special-actions-in-prompt nil))
    (should (equal (task-compile--target-collection '("a" "b"))
                   '("a" "b")))))

(ert-deftest task-compile-make-targets ()
  (unless (executable-find "make")
    (ert-skip "make not installed"))
  (should (equal (task-compile--make-targets
                  (task-compile-test--fixture "Makefile"))
                 '("all" "build" "clean" "test"))))

(ert-deftest task-compile-task-targets ()
  (unless (executable-find "task")
    (ert-skip "task not installed"))
  (should (equal (task-compile--task-targets
                  (task-compile-test--fixture "Taskfile.yml"))
                 '("build" "default" "test"))))

(ert-deftest task-compile-task-targets-namespaced ()
  (unless (executable-find "task")
    (ert-skip "task not installed"))
  (should (equal (task-compile--task-targets
                  (task-compile-test--fixture "Taskfile-namespaced.yml"))
                 '("lint" "test:api" "test:core"))))

(ert-deftest task-compile-just-targets ()
  (unless (executable-find "just")
    (ert-skip "just not installed"))
  (should (equal (task-compile--just-targets
                  (task-compile-test--fixture "Justfile"))
                 '("build" "default" "test"))))

(ert-deftest task-compile-build-command ()
  (should (equal (task-compile--build-command
                  (task-compile-test--fixture "Makefile")
                  '("build" "test"))
                 (format "make -C %s -f %s build test"
                         (shell-quote-argument
                          (file-name-directory
                           (task-compile-test--fixture "Makefile")))
                         (shell-quote-argument "Makefile"))))
  (should (equal (task-compile--build-command
                  (task-compile-test--fixture "Taskfile.yml")
                  '("build"))
                 (format "task -t %s build"
                         (shell-quote-argument
                          (task-compile-test--fixture "Taskfile.yml")))))
  (should (equal (task-compile--build-command
                  (task-compile-test--fixture "Justfile")
                  nil)
                 (format "just -f %s"
                         (shell-quote-argument
                          (task-compile-test--fixture "Justfile"))))))

(ert-deftest task-compile-main-command-runs-selection ()
  (task-compile-test-with-fixture-buffer
    (let ((runner-file (task-compile-test--fixture "Makefile"))
          ran-command)
      (cl-letf (((symbol-function 'task-compile--discover-files)
                 (lambda () (list runner-file)))
                ((symbol-function 'task-compile--targets)
                 (lambda (_file) '("build" "test")))
                ((symbol-function 'task-compile--prompt)
                 (lambda (&rest _) '(:action done :targets ("build" "test"))))
                ((symbol-function 'task-compile--start-compilation)
                 (lambda (command) (setq ran-command command))))
        (task-compile)
        (should (equal ran-command
                       (task-compile--build-command runner-file
                                                   '("build" "test"))))))))

(provide 'task-compile-tests)
;;; task-compile-tests.el ends here
