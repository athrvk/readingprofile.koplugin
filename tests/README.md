# Tests

The suite was cut in half once, from 1,061 to about 500 tests, because it had grown a test per case. These rules keep it from growing back.

## Writing a test

1. **A test is a rule a reader would notice when it breaks,** or damage to their history, privacy or KOReader. Its name says the rule. No test for how something is done inside.
2. **One rule, one test, a table of cases.** A new case is a new row, with a word for what is special about it. `each_case(rows, check)` runs them all and names every bad one. A row is data and the check is the same for all: if rows bring their own checks, it is several tests in one, and nothing is won. Leave such tests apart.
3. **Look for the rule first.** If a spec already has it, add a row there. Check a rule once, at the lowest level that can show it: a calculation in `logic/`, KOReader's part in `plugin/`, how all plays together in `shelf.lua` and `profile_e2e.lua`.
4. **A bug that was fixed is a new row,** not a new test.
5. **Use a book that is hard for the rule.** Take one from the shelf in `fixtures/books/make.lua`. What must hold for every book belongs into `shelf.lua`, where a new kind of book is one more row. Whole novels are read by `long/`, before a release.
6. **No real time, no chance.** The clock is moved by the test, random numbers have a seed. Compare exact words only in the spec that owns them.
7. **It has to be able to fail.** Break the code once on purpose and see it fail before you keep it.
8. **One test for each of our own tools** in `tools/`: that it gives the right answer. No reader runs them.
9. **A row must be able to find something the others can't.** If every row reads a whole book, three or four are plenty.

While you work, run the specs of what you change: `luajit tests/test_logic.lua finish`, or `tests/test_plugin.lua opening`. Run everything once before a commit.

## The limit

`limits.lua` holds the most tests a spec may have, and the runner fails above it. A few older specs have a higher limit of their own: it may go down, never up. When a spec is full, look for cases of one rule in it. If there are none, the module does more than one thing, and so does its spec: split both.

A spec takes a few seconds. What needs longer is a measurement and belongs into `tools/` or `long/`.
