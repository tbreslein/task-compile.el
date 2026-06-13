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

;; `task-compile' provides an interactive command to discover and run
;; targets from Makefile, Taskfile, and Justfile files found by walking
;; upward from the current buffer's directory.
;;
;; Usage:
;;   M-x task-compile
;;
;; Repeated target selection builds up a command incrementally.  Finish with
;; `[done]' or `C-c C-t d', edit the command with `[edit]' or `C-c C-t e',
;; or cancel with `[cancel]' or `C-c C-t c'.
;;
;; Example keybinding:
;;   (keymap-set global-map "C-c t" #'task-compile)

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
  '("make" "task" "just")
  "Preferred runner order for discovery and selection.

Each element must be one of the strings `make', `task', or `just'.
Only runners listed here are searched for at all."
  :type '(repeat (choice (const "make")
			 (const "task")
			 (const "just"))))

(defconst task-compile--runner-name-alist
  '(("make" . make)
    ("task" . task)
    ("just" . just))
  "Mapping from user-facing runner names to internal runner symbols.")

(defcustom task-compile-home-directory
  (expand-file-name "~")
  "Preferred directory at which the upward file search stops.

If the current buffer is not inside this directory, the search stops at
filesystem root instead."
  :type 'directory)

(defcustom task-compile-special-actions
  '(("[done]" . task-compile-action-done)
    ("[edit]" . task-compile-action-edit)
    ("[cancel]" . task-compile-action-cancel))
  "Alist mapping special completion labels to handler functions.

Each value should be a function of three arguments: FILE, TARGETS, and
SELECTED.  It should return an action plist like the built-in handlers do,
or perform its own side effects.

To add a custom entry, use `add-to-list' with a cons cell.  For example:

  (defun my-task-compile-copy-command (file _targets selected)
    (kill-new (task-compile--build-command file selected))
    (message \"Copied task-compile command\")
    (list :action (quote cancel)))

  (add-to-list (quote task-compile-special-actions)
               (cons \"[copy]\" (function my-task-compile-copy-command))
               t)

To add a minibuffer keybinding for that action:

  (defun my-task-compile-select-copy ()
    (interactive)
    (task-compile--select-special-handler
     (function my-task-compile-copy-command)))

  (add-to-list (quote task-compile-minibuffer-special-keybindings)
               (cons \"C-c C-t y\" (function my-task-compile-select-copy))
               t)"
  :type '(alist :key-type string :value-type function))

(defcustom task-compile-list-special-actions-in-prompt t
  "Whether to list special actions in the target `completing-read' prompt.

When nil, special actions remain available through the commands
`task-compile-select-done', `task-compile-select-edit', and
`task-compile-select-cancel'.

By default, `task-compile' sets the temporary minibuffer bindings from
`task-compile-minibuffer-special-keybindings' while reading targets.  If you
prefer to bind those commands globally for must-match minibuffers, you may
instead add bindings to `minibuffer-local-must-match-map'."
  :type 'boolean)

(defcustom task-compile-minibuffer-special-keybindings
  '(("C-c C-t d" . task-compile-select-done)
    ("C-c C-t e" . task-compile-select-edit)
    ("C-c C-t c" . task-compile-select-cancel))
  "Bindings installed only while `task-compile' reads targets in the minibuffer.

Set this to nil to disable the temporary `task-compile' minibuffer bindings."
  :type '(alist :key-type string :value-type function))

(defconst task-compile--edit-buffer-name "*task-compile-edit*")

(defvar task-compile--pending-special-handler nil
  "Special action handler selected from the minibuffer.")

(defvar task-compile--enable-minibuffer-special-keybindings nil
  "Whether to install temporary task-compile bindings in the active minibuffer.")

(defun task-compile--special-labels ()
  "Return the configured special completion labels."
  (mapcar #'car task-compile-special-actions))

(defun task-compile--target-sort (candidates)
  "Sort CANDIDATES with special options first."
  (let ((special (task-compile--special-labels)))
    (sort (copy-sequence candidates)
          (lambda (a b)
            (let ((pa (cl-position a special :test #'equal))
                  (pb (cl-position b special :test #'equal)))
              (cond
               ((and pa pb) (< pa pb))
               (pa t)
               (pb nil)
               (t (string-lessp a b))))))))

(defun task-compile--target-table (targets)
  "Return a completion table for TARGETS with special options pinned first."
  (let ((candidates (append (task-compile--special-labels) targets)))
    (lambda (string pred action)
      (if (eq action 'metadata)
          '(metadata
            (display-sort-function . task-compile--target-sort)
            (cycle-sort-function . identity))
        (complete-with-action action candidates string pred)))))

(defun task-compile--target-collection (targets)
  "Return the completion collection to use for TARGETS."
  (if task-compile-list-special-actions-in-prompt
      (task-compile--target-table targets)
    targets))

(defun task-compile--minibuffer-setup ()
  "Install task-compile-specific minibuffer bindings in the current minibuffer."
  (when task-compile--enable-minibuffer-special-keybindings
    (let ((map (make-sparse-keymap)))
      (dolist (binding task-compile-minibuffer-special-keybindings)
        (keymap-set map (car binding) (cdr binding)))
      (use-local-map (make-composed-keymap map (current-local-map))))))

(defun task-compile--select-special-handler (handler)
  "Select special action HANDLER from the active task-compile minibuffer."
  (unless (minibufferp (current-buffer))
    (user-error "This command can only be used from a task-compile minibuffer"))
  (setq task-compile--pending-special-handler handler)
  (exit-minibuffer))

(defun task-compile-select-done ()
  "Finish target selection from the task-compile minibuffer."
  (interactive)
  (task-compile--select-special-handler #'task-compile-action-done))

(defun task-compile-select-edit ()
  "Edit the current task-compile command from the minibuffer."
  (interactive)
  (task-compile--select-special-handler #'task-compile-action-edit))

(defun task-compile-select-cancel ()
  "Cancel task-compile target selection from the minibuffer."
  (interactive)
  (task-compile--select-special-handler #'task-compile-action-cancel))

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

(defun task-compile--runner-symbol (runner)
  "Return the internal symbol for RUNNER.

RUNNER may be a string from `task-compile-runner-preference' or an
internal runner symbol."
  (pcase runner
    ((or 'make 'task 'just) runner)
    ((pred stringp)
     (or (cdr (assoc runner task-compile--runner-name-alist))
         (error "Invalid task-compile runner preference: %S" runner)))
    (_ (error "Invalid task-compile runner: %S" runner))))

(defun task-compile--runner-name (runner)
  "Return the user-facing name string for RUNNER."
  (symbol-name (task-compile--runner-symbol runner)))

(defun task-compile--runner-program (runner)
  "Return the external program name for RUNNER."
  (task-compile--runner-name runner))

(defun task-compile--preferred-runners ()
  "Return preferred runner symbols in configured order."
  (mapcar #'task-compile--runner-symbol task-compile-runner-preference))

(defun task-compile--runner-names (runner)
  "Return recognized file names for RUNNER.

RUNNER must be the internal symbol `make', `task', or `just'."
  (pcase (task-compile--runner-symbol runner)
    ('make task-compile-makefile-names)
    ('task task-compile-taskfile-names)
    ('just task-compile-justfile-names)))

(defun task-compile--all-names ()
  "Return recognized runner file names in preferred order."
  (apply #'append
         (mapcar (lambda (runner)
                   (copy-sequence (task-compile--runner-names runner)))
		 (task-compile--preferred-runners))))

(defun task-compile--file-type (file)
  "Return the runner type symbol for FILE: `make', `task', or `just'."
  (let ((name (file-name-nondirectory file)))
    (cond
     ((member name task-compile-makefile-names) 'make)
     ((member name task-compile-taskfile-names) 'task)
     ((member name task-compile-justfile-names) 'just)
     (t (error "Unrecognized task-compile file: %s" file)))))

(defun task-compile--file-type-label (file)
  "Return a human-readable label for FILE's runner type."
  (task-compile--runner-name (task-compile--file-type file)))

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

(defun task-compile--parent-directory (dir)
  "Return the parent directory of DIR, or nil at filesystem root."
  (let ((parent (file-name-directory (directory-file-name dir))))
    (unless (or (null parent)
                (string= (directory-file-name dir)
                         (directory-file-name parent)))
      parent)))

(defun task-compile--discover-files ()
  "Find configured runner files from the current buffer's directory upward.

The search respects `task-compile-runner-preference'."
  (unless (buffer-file-name)
    (user-error "Current buffer is not visiting a file"))
  (let ((dir (file-name-directory (buffer-file-name)))
        (home (directory-file-name task-compile-home-directory))
        files)
    (while dir
      (let ((entries (condition-case nil
                         (directory-files dir nil nil t)
                       (file-error nil))))
        (dolist (name (task-compile--all-names))
          (when (member name entries)
            (cl-pushnew (expand-file-name name dir) files :test #'string=))))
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
                                            (task-compile--file-type-label file)
                                            (file-relative-name file task-compile-home-directory))
                                    file))
                            files))
           (selection (completing-read "Select runner file: " choices nil t)))
      (cdr (assoc selection choices)))))

(defun task-compile--make-targets (file)
  "Return Makefile targets from FILE."
  (let ((output (task-compile--process-output
                 (task-compile--runner-program 'make)
                 (list "-pqrR" "-f" file)
                 '(0 1)))
        targets)
    (with-temp-buffer
      (insert output)
      (goto-char (point-min))
      (while (re-search-forward
              "^\\([a-zA-Z0-9_.@%-][^$#/: 	=]*\\):\\([^=]\\|$\\)"
              nil t)
        (let ((target (match-string 1)))
          (unless (or (string-prefix-p "." target)
                      (member target '("Makefile" "makefile" "GNUmakefile")))
            (push target targets)))))
    (sort (delete-dups (nreverse targets)) #'string<)))

(defun task-compile--task-targets (file)
  "Return Taskfile task names from FILE."
  (let ((output (task-compile--process-output
                 (task-compile--runner-program 'task)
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
                 (task-compile--runner-program 'just)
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
            ('make
             (format "make -C %s -f %s"
                     (shell-quote-argument dir)
                     (shell-quote-argument name)))
            ('task (format "%s -t %s"
                           (task-compile--runner-program 'task)
                           (shell-quote-argument file)))
            ('just (format "%s -f %s"
                           (task-compile--runner-program 'just)
                           (shell-quote-argument file)))))
         (full-command (if (string-empty-p args)
                           base-command
                         (format "%s %s" base-command args))))
    full-command))

(defun task-compile--remaining-targets (targets selected)
  "Return TARGETS with any SELECTED entries removed."
  (cl-remove-if (lambda (target)
                  (member target selected))
		targets))

(defun task-compile--prompt (file targets selected)
  "Recursively prompt for targets from FILE.

TARGETS is the complete target list.  SELECTED contains the targets chosen so
far."
  (let ((available-targets (task-compile--remaining-targets targets selected)))
    (if (and (null available-targets)
             (not task-compile-list-special-actions-in-prompt))
        (task-compile-action-done file targets selected)
      (let* ((task-compile--pending-special-handler nil)
             (task-compile--enable-minibuffer-special-keybindings t)
             (choice (minibuffer-with-setup-hook
                         #'task-compile--minibuffer-setup
                       (completing-read
                        (if selected
                            (format "Target (selected: %s): "
                                    (mapconcat #'identity selected ", "))
                          "Target: ")
                        (task-compile--target-collection available-targets)
                        nil t)))
             (handler (or task-compile--pending-special-handler
                          (cdr (assoc choice task-compile-special-actions)))))
        (cond
         (handler (funcall handler file targets selected))
         ((member choice available-targets)
          (task-compile--prompt file targets (append selected (list choice))))
         (t (error "Unknown task-compile choice: %s" choice)))))))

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
  "Interactively choose a runner file and one or more targets, then run them.

Target selection continues until you choose a special action such as done,
edit, or cancel."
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
