# Start in Databricks without a terminal

In **Workspace → Create → Git folder**, enter `https://github.com/proofofreach/next-dollar.git`. Open the folder in the Databricks workspace. A private repository requires a Git credential.

## Explore the sample

Open [00_START_HERE](../00_START_HERE.py), attach notebook compute and select **Run all**. Open the saved example while the SQL build runs. Then select **Open Budget review** below the example. Bookmark this published dashboard. The notebook never requires ad credentials.

- **Requirements.** You need notebook compute, permission to create a schema and its tables, views and functions in Unity Catalog, an accessible SQL warehouse and permission to create and publish a dashboard in your workspace home. Compute can incur charges.
- **Where it writes.** It chooses the `workspace` catalog if visible, otherwise `main`. It creates `next_dollar_sample_<hash>` for your user and notebook path. Set `catalog` or `warehouse` in the build cell to select another catalog or warehouse by name. Keep company data out of this schema.
- **What it creates.** A deterministic sample, the SQL model, checks, and a dashboard that uses the viewer’s credentials. No Genie space, plan acceptance, scheduled jobs or alerts. **Test results** starts with no plan. Use the CLI installation for full verification and Genie.
- **Returning.** Running the same notebook again reuses the completed build and published dashboard. It leaves dashboard edits alone. A different path, user or catalog gets a separate sample.
- **If setup stops.** The saved example still works. Check the error, confirm access to the printed catalog and warehouse, then rerun. A failed build may leave sample tables. The notebook can rebuild them in its own marked schema.

## Connect company data

Open [02_company_setup](../02_company_setup.py). Run the cells in order. Leave approval switches off during review. Steps 3 and 4 refresh check and proposal tables.

1. Select a SQL warehouse and a **different schema** for your company.
2. Enter the [three required tables](input-contract.md). Check the generated views and totals before enabling writes.
3. Check [readiness](readiness.md) and confirm the conversion lag.
4. Review [campaign matches](mapping.md). Approve only links you verified.
5. Build and open **Budget review**. Stop here for review only. Use [01_budget_review](../01_budget_review.py) for the slider with your chosen catalog and schema.

In step 5 the notebook builds the model. Outside a bundle deployment it also creates the dashboard and the Genie agent, publishes the dashboard, and records both in the table `install_state`. A later run updates the same two objects.

### Notebook-only limits

- No scheduled jobs. Build again from step 5.
- No SQL alerts and no daily build. Use `scripts/install.sh` and `scripts/monitor.sh` for monitoring.
- No verify job, so no full test suite and no Genie evaluation.

An analyst can stage and record a plan in step 6 after approval. Step 7 explains monitoring options. The software never changes an ad account.

## Remove the sample

Move the **Next Dollar · Sample budget review** dashboard to Trash in your workspace home. In Catalog Explorer, confirm the exact `next_dollar_sample_<hash>` schema printed by your notebook. Verify its contents are disposable sample objects before deleting that schema. Do not delete a company or CLI deployment schema.
