# What cannot be undone

Read this before changing the code that writes files.

- **Save replaces the contents of the reader's file.** Clearleaf keeps no older version. Before writing, it checks that the file has not changed since it was opened, and stops if it has. Keep that check.
- **Save As and Save Copy replace a file** when the reader picks an existing name and confirms.
- **Don't Save and Discard Changes delete the draft.** Both ask first.

Nothing in this repository publishes, sends messages, or changes data anywhere else.
