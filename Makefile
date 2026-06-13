EMACS ?= emacs

ELISP = task-compile.el test/task-compile-tests.el
BATCH = $(EMACS) -Q --batch -L . -L test

.PHONY: test compile clean

test:
	$(BATCH) -l test/task-compile-tests.el -f ert-run-tests-batch-and-exit

compile:
	$(BATCH) -f batch-byte-compile $(ELISP)

clean:
	rm -f *.elc test/*.elc
