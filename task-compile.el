;;; task-compile.el --- Interactive runner for Makefile/Taskfile/Justfile targets  -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Tommy Breslein

;; Author: Tommy Breslein <https://codeberg.org/tbreslein>
;; Maintainer: Tommy Breslein <https://codeberg.org/tbreslein>
;; Version: 0.1.0
;; Package-Requires: ((emacs "28.1"))
;; Keywords: tools, processes
;; URL: https://codeberg.org/tbreslein/task-compile.el
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is not part of GNU Emacs.

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; `task-compile' discovers Makefile, Taskfile, and Justfile targets by
;; walking upward from the current buffer's directory.

;;; Code:

(require 'cl-lib)
(require 'sh-script)
(require 'subr-x)

(defgroup task-compile nil
  "Interactive runner for Makefile/Taskfile/Justfile targets."
  :group 'tools
  :prefix "task-compile-")

(defcustom task-compile-makefile-names
  '("Makefile" "makefile" "GNUmakefile")
  "Base names recognized as Makefiles."
  :type '(repeat string))

(defcustom task-compile-taskfile-names
  '("Taskfile.yml" "Taskfile.yaml" "taskfile.yml" "taskfile.yaml")
  "Base names recognized as Taskfiles."
  :type '(repeat string))

(defcustom task-compile-justfile-names
  '("Justfile" "justfile")
  "Base names recognized as Justfiles."
  :type '(repeat string))

(defcustom task-compile-runner-preference
  '(make task just)
  "Preferred runner order for discovery and selection.

Only runners listed here are searched for at all."
  :type '(repeat (choice (const make)
                         (const task)
                         (const just))))

(defcustom task-compile-home-directory
  (expand-file-name "~")
  "Preferred directory at which the upward file search stops.

If the current buffer is not inside this directory, the search stops at
filesystem root instead."
  :type 'directory)

(defconst task-compile--edit-buffer-name "*task-compile-edit*")
(defconst task-compile--special-actions '("[done]" "[edit]" "[cancel]"))

(defvar task-compile--pending-special-action nil
  "Special action selected from the minibuffer.")

(defun task-compile--file-type (file)
  "Return the runner type symbol for FILE: `make', `task', or `just'."
  (let ((name (file-name-nondirectory file)))
    (cond
     ((member name task-compile-makefile-names) 'make)
     ((member name task-compile-taskfile-names) 'task)
     ((member name task-compile-justfile-names) 'just)
     (t (error "Unrecognized task-compile file: %s" file)))))

(defun task-compile--parent-directory (dir)
  "Return the parent directory of DIR, or nil at filesystem root."
  (let ((parent (file-name-directory (directory-file-name dir))))
    (unless (or (null parent)
                (string= (directory-file-name dir)
                         (directory-file-name parent)))
      parent)))

(defun task-compile--process-output (program args &optional ok-statuses)
  "Run PROGRAM with ARGS and return its standard output.

OK-STATUSES defaults to `(0)'.  Signal a `user-error' if PROGRAM is
unavailable or exits with a status not listed there."
  (unless (executable-find program)
    (user-error "Required executable not found: %s" program))
  (let ((ok-statuses (or ok-statuses '(0))))
    (with-temp-buffer
      (let ((status (apply #'process-file program nil '(t nil) nil args)))
        (unless (member status ok-statuses)
          (user-error "Command failed (%s): %s %s"
                      status program (string-join args " ")))
        (buffer-string)))))

(defun task-compile--select-special-action (action)
  "Select special ACTION from the active task-compile minibuffer."
  (unless (minibufferp (current-buffer))
    (user-error "This command can only be used from a task-compile minibuffer"))
  (setq task-compile--pending-special-action action)
  (exit-minibuffer))

(defun task-compile-select-done ()
  "Finish target selection from the task-compile minibuffer."
  (interactive)
  (task-compile--select-special-action 'done))

(defun task-compile-select-edit ()
  "Edit the current task-compile command from the minibuffer."
  (interactive)
  (task-compile--select-special-action 'edit))

(defun task-compile-select-cancel ()
  "Cancel task-compile target selection from the minibuffer."
  (interactive)
  (task-compile--select-special-action 'cancel))

(defun task-compile-action-done (_file _targets selected)
  "Finish selection and compile SELECTED targets."
  (list :action 'done :targets selected))

(defun task-compile-action-edit (file _targets selected)
  "Open an editable command buffer for FILE and SELECTED targets."
  (task-compile--edit-buffer file selected)
  '(:action edit))

(defun task-compile-action-cancel (_file _targets _selected)
  "Cancel task selection."
  '(:action cancel))

(defun task-compile--minibuffer-setup ()
  "Install task-compile-specific minibuffer bindings in the current minibuffer."
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-t d") #'task-compile-select-done)
    (define-key map (kbd "C-c C-t e") #'task-compile-select-edit)
    (define-key map (kbd "C-c C-t c") #'task-compile-select-cancel)
    (use-local-map (make-composed-keymap map (current-local-map)))))

(defun task-compile--special-action (choice)
  "Return the special action symbol for CHOICE, or nil."
  (pcase choice
    ("[done]" 'done)
    ("[edit]" 'edit)
    ("[cancel]" 'cancel)))

(defun task-compile--discover-files ()
  "Find configured runner files from the current buffer's directory upward."
  (unless (buffer-file-name)
    (user-error "Current buffer is not visiting a file"))
  (let ((dir (file-name-directory (buffer-file-name)))
        (home (directory-file-name (expand-file-name task-compile-home-directory)))
        files)
    (while dir
      (let ((entries (condition-case nil
                         (directory-files dir nil nil t)
                       (file-error nil))))
        (dolist (runner task-compile-runner-preference)
          (dolist (name (pcase runner
                          ((or 'make "make") task-compile-makefile-names)
                          ((or 'task "task") task-compile-taskfile-names)
                          ((or 'just "just") task-compile-justfile-names)
                          (_ (error "Invalid task-compile runner: %S" runner))))
            (when (member name entries)
              (cl-pushnew (expand-file-name name dir) files :test #'string=)))))
      (setq dir (if (string= (directory-file-name dir) home)
                    nil
                  (task-compile--parent-directory dir))))
    (nreverse files)))

(defun task-compile--choose-file (files)
  "Prompt for one runner file from FILES."
  (if (= 1 (length files))
      (car files)
    (let* ((choices (mapcar (lambda (file)
                              (cons (format "%s: %s"
                                            (symbol-name (task-compile--file-type file))
                                            (file-relative-name file task-compile-home-directory))
                                    file))
                            files))
           (selection (completing-read "Select runner file: " choices nil t)))
      (cdr (assoc selection choices)))))

(defun task-compile--make-targets (file)
  "Return Makefile targets from FILE."
  (let ((output (task-compile--process-output
                 "make"
                 (list "-pqrR" "-f" file)
                 '(0 1)))
        targets
        (file-name (file-name-nondirectory file)))
    (with-temp-buffer
      (insert output)
      (goto-char (point-min))
      (while (re-search-forward
              "^\\([a-zA-Z0-9_.@%/-][^$#:= \t]*\\):\\(?:[[:space:]]\\|$\\)"
              nil t)
        (let ((target (match-string 1)))
          (unless (or (string-prefix-p "." target)
                      (string= target file-name)
                      (string= target file))
            (push target targets)))))
    (sort (delete-dups (nreverse targets)) #'string<)))

(defun task-compile--task-targets (file)
  "Return Taskfile task names from FILE."
  (let ((output (task-compile--process-output
                 "task"
                 (list "--list-all" "--taskfile" file)))
        targets)
    (with-temp-buffer
      (insert output)
      (goto-char (point-min))
      (while (re-search-forward "^\\* \\(.+?\\):\\(?:[[:space:]]\\|$\\)" nil t)
        (push (string-trim (match-string 1)) targets)))
    (sort (delete-dups (nreverse targets)) #'string<)))

(defun task-compile--just-targets (file)
  "Return Justfile recipe names from FILE."
  (let ((output (task-compile--process-output
                 "just"
                 (list "--list" "--justfile" file)))
        targets)
    (with-temp-buffer
      (insert output)
      (goto-char (point-min))
      (when (re-search-forward "^Available recipes:" nil t)
        (forward-line 1)
        (while (looking-at "^[[:space:]]+\\([^[:space:]:#\n]+\\)")
          (push (match-string 1) targets)
          (forward-line 1))))
    (sort (delete-dups (nreverse targets)) #'string<)))

(defun task-compile--targets (file)
  "Return the list of available targets for FILE."
  (pcase (task-compile--file-type file)
    ('make (task-compile--make-targets file))
    ('task (task-compile--task-targets file))
    ('just (task-compile--just-targets file))))

(defun task-compile--start-compilation (command)
  "Set `compile-command' to COMMAND and invoke `compile' interactively."
  (setq compile-command command)
  (call-interactively #'compile))

(defun task-compile--build-command (file targets)
  "Build the shell command to run TARGETS with the runner in FILE."
  (let* ((dir (file-name-directory file))
         (name (file-name-nondirectory file))
         (args (mapconcat #'shell-quote-argument targets " "))
         (base-command
          (pcase (task-compile--file-type file)
            ('make (format "make -C %s -f %s"
                           (shell-quote-argument dir)
                           (shell-quote-argument name)))
            ('task (format "task -t %s"
                           (shell-quote-argument file)))
            ('just (format "just -f %s"
                           (shell-quote-argument file)))))
         (full-command (if (string-empty-p args)
                           base-command
                         (format "%s %s" base-command args))))
    full-command))

(defun task-compile--prompt (file targets selected)
  "Recursively prompt for targets from FILE.

TARGETS is the complete target list.  SELECTED contains the targets chosen so
far."
  (let ((available-targets (cl-remove-if (lambda (target)
                                           (member target selected))
                                         targets))
        (task-compile--pending-special-action nil))
    (let ((choice (minibuffer-with-setup-hook
                     #'task-compile--minibuffer-setup
                   (completing-read
                    (if selected
                        (format "Target (selected: %s): "
                                (mapconcat #'identity selected ", "))
                      "Target: ")
                    (append task-compile--special-actions available-targets)
                    nil t))))
      (pcase (or task-compile--pending-special-action
                 (task-compile--special-action choice))
        ('done (task-compile-action-done file targets selected))
        ('edit (task-compile-action-edit file targets selected))
        ('cancel (task-compile-action-cancel file targets selected))
        (_ (if (member choice available-targets)
               (task-compile--prompt file targets (append selected (list choice)))
             (error "Unknown task-compile choice: %s" choice)))))))

(defun task-compile--edit-buffer (file selected)
  "Open a temporary `sh-mode' buffer to edit the command for FILE and SELECTED."
  (let ((command (task-compile--build-command file selected))
        (map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'task-compile-edit-confirm)
    (define-key map (kbd "C-c C-k") #'task-compile-edit-cancel)
    (with-current-buffer (get-buffer-create task-compile--edit-buffer-name)
      (erase-buffer)
      (sh-mode)
      (setq-local header-line-format
                  "task-compile edit: C-c C-c to run, C-c C-k to cancel")
      (set-keymap-parent map sh-mode-map)
      (use-local-map map)
      (insert command)
      (goto-char (point-min))
      (set-buffer-modified-p nil)
      (pop-to-buffer (current-buffer)))))

(defun task-compile-edit-confirm ()
  "Confirm the edited command and run it through `compile'."
  (interactive)
  (let ((command (string-trim (buffer-string)))
        (window (selected-window)))
    (when (string-empty-p command)
      (user-error "Command is empty"))
    (quit-window 'kill window)
    (task-compile--start-compilation command)))

(defun task-compile-edit-cancel ()
  "Cancel editing and abort."
  (interactive)
  (quit-window 'kill (selected-window))
  (message "task-compile cancelled"))

;;;###autoload
(defun task-compile ()
  "Interactively choose a runner file and one or more targets, then run them."
  (interactive)
  (unless (buffer-file-name)
    (user-error "Current buffer is not visiting a file"))
  (let* ((files (task-compile--discover-files))
         (file (if files
                   (task-compile--choose-file files)
                 (user-error "No Makefile, Taskfile, or Justfile found")))
         (targets (task-compile--targets file)))
    (pcase (task-compile--prompt file targets nil)
      (`(:action done :targets ,selected)
       (task-compile--start-compilation
        (task-compile--build-command file selected)))
      (_ nil))))

(provide 'task-compile)
;;; task-compile.el ends here
