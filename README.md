# task-compile

`task-compile` is an Emacs command for discovering and running targets from nearby `Makefile`, `Taskfile`, and `Justfile` files.

Small disclaimer: I've been using this as a small local package in my emacs config for some time, and just now decided to put this into a dedicated emacs package; hence the small commit history lol

## Features

- Walks upward from the current buffer to find supported runner files
- Extracts available targets from `make`, `task`, and `just`
- Lets you select multiple targets interactively
- Supports quick special actions for done, edit, and cancel
- Runs the final command through Emacs `compile`

## Installation

Load `task-compile.el` from your `load-path`, then bind `task-compile`:

```elisp
(require 'task-compile)
(keymap-set global-map "C-c t" #'task-compile)
```

With `use-package`:

```elisp
(use-package task-compile
  :vc (:url "https://codeberg.org/tbreslein/task-compile.el")
  :bind ("C-c t" . task-compile))
```

## Requirements

`task-compile` shells out to the relevant external tool for discovery and
execution:

- `make` for Makefiles
- `task` for Taskfiles
- `just` for Justfiles

You only need the tools for the runners you actually use.

## Usage

Run:

```text
M-x task-compile
```

The command first finds nearby runner files by walking upward from the current
buffer's directory. If it finds more than one candidate, it asks which file to
use.

It then lets you select targets repeatedly to build up the final command. While
selecting targets, these minibuffer commands are available by default:

- `C-c C-t d` — finish selection and run the command
- `C-c C-t e` — edit the generated command before running it
- `C-c C-t c` — cancel

## Customization

You can customize the package through `M-x customize-group RET task-compile RET`
or in Lisp. For example:

```elisp
;; Prefer Makefiles first, then Taskfiles, then Justfiles.
;; Remove an entry to disable that runner entirely.
(setq task-compile-runner-preference '("make" "task" "just"))

;; Example: prefer just, and ignore task completely.
;; (setq task-compile-runner-preference '("just" "make"))

;; Stop searching for runner files once this directory is reached.
;; By default this is your home directory.
;; (setq task-compile-home-directory "~/projects/")

;; Show or hide the special actions like [done], [edit], and [cancel]
;; in the completion list itself.
;; (setq task-compile-list-special-actions-in-prompt nil)

;; Change the temporary minibuffer keybindings used while selecting targets.
(setq task-compile-minibuffer-special-keybindings
      '(("C-c C-t d" . task-compile-select-done)
        ("C-c C-t e" . task-compile-select-edit)
        ("C-c C-t c" . task-compile-select-cancel)))

;; Add your own special action.
(defun my-task-compile-copy-command (file _targets selected)
  (kill-new (task-compile--build-command file selected))
  (message "Copied task-compile command")
  '(:action cancel))

(add-to-list 'task-compile-special-actions
             '("[copy]" . my-task-compile-copy-command)
             t)

;; Optionally add a minibuffer key for that custom action too.
(defun my-task-compile-select-copy ()
  (interactive)
  (task-compile--select-special-handler #'my-task-compile-copy-command))

(add-to-list 'task-compile-minibuffer-special-keybindings
             '("C-c C-t y" . my-task-compile-select-copy)
             t)

;; If you prefer not to show special actions in the completion list,
;; you can still use their minibuffer keybindings.
;; (setq task-compile-list-special-actions-in-prompt nil)
```

Useful variables:

- `task-compile-runner-preference`
- `task-compile-home-directory`
- `task-compile-special-actions`
- `task-compile-list-special-actions-in-prompt`
- `task-compile-minibuffer-special-keybindings`

## License

GPL-3.0-or-later.

## Development

```text
make test
make compile
```
