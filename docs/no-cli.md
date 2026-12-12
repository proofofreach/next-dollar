# Install with no CLI

You can build the tables, the functions, the dashboard and the Genie agent from the Start here notebook alone. This is a reduced install.

1. In your workspace, open **Workspace > Create > Git folder**, and enter the repository URL.
2. Open `00_start_here` in the Git folder.
3. Set the widgets of each step and run the cells in order (see the notebook).

In step 5 the notebook builds the model. Outside a bundle deployment it also creates the dashboard and the Genie agent, publishes the dashboard, and records both in the table `install_state`. A later run updates the same two objects.

Limits:

- No jobs: no `next_dollar_build`, `next_dollar_setup` or `next_dollar_verify`. Build again from step 5.
- No SQL alerts and no daily build. Use `scripts/install.sh` and `scripts/monitor.sh` for monitoring.
- No verify job, so no full test suite and no Genie evaluation.
- A private repository needs a Git credential in the workspace ([Git folders](https://docs.databricks.com/aws/en/repos/git-operations-with-repos)).

`scripts/test_first_run.sh` tests this path without a browser: it imports the repo to a workspace folder and runs the notebook as a one-time job with parameters. Widget rendering in the browser has not been checked yet.
