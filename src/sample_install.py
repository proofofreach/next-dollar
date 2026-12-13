"""One sample per notebook and user. Never patch an existing dashboard or use a company schema."""
import hashlib
import json
import re

from nd_runner import DEFAULTS, INSTALL_STATE_DDL, Runner, _scripts


def install(w, spark, path, catalog="", warehouse=""):
    from databricks.sdk.errors import NotFound

    choices = [wh for wh in w.warehouses.list() if wh.id and (not warehouse or wh.name == warehouse)]
    if not choices:
        raise ValueError("Choose an accessible SQL warehouse or ask for CAN USE. The example above still works.")
    wh = max(choices, key=lambda x: (getattr(x.state, "value", "") == "RUNNING", bool(x.enable_serverless_compute)))
    if not catalog:
        catalogs = {row[0] for row in spark.sql("show catalogs").collect()}
        catalog = next((c for c in ("workspace", "main") if c in catalogs), "")
    if not re.fullmatch("[a-zA-Z_][a-zA-Z0-9_]*", catalog):
        raise ValueError("Set catalog to a writable Unity Catalog name containing letters, digits and underscores.")
    user = spark.sql("select current_user()").first()[0]
    key = hashlib.sha256(f"{user}\n{path}".encode()).hexdigest()[:16]
    schema = f"next_dollar_sample_{key}"
    cs = f"{catalog}.{schema}"
    marker = f"Next Dollar synthetic sample {key}"
    print(f"Using {cs} and warehouse {wh.name}.")
    spark.sql(f"create schema if not exists {cs} comment '{marker}'")
    own = spark.sql(f"""select schema_owner = current_user() and comment = '{marker}'
                        from {catalog}.information_schema.schemata where schema_name = '{schema}'""").first()
    if not own or not own[0]:
        raise ValueError(f"Cannot verify ownership of {cs}. Choose another catalog. No tables were changed.")
    spark.sql(INSTALL_STATE_DDL.format(CS=cs))
    state = {r.kind: r.id for r in spark.sql(
        f"select kind, max_by(id, created_at) as id from {cs}.install_state group by kind").collect()}
    host = w.config.host.rstrip("/")
    api = "/api/2.0/lakeview/dashboards"

    def remember(kind, identifier, url=""):
        spark.sql(f"insert into {cs}.install_state values (:kind, :id, :url, current_timestamp(), current_user())",
                  args={"kind": kind, "id": identifier, "url": url})

    if "built" not in state:
        runner = Runner(spark, dict(DEFAULTS, catalog=catalog, schema=schema, enable_ai="false"), say=lambda _: None)
        print("Building 80 synthetic campaigns, checking the inputs and comparing plans…")
        runner.run_stage("demo")
        runner.run_stage("build")
        remember("built", key)
    did = state.get("dashboard")
    if did:
        try:
            w.lakeview.get(did)
        except NotFound:
            did = None
    reused = bool(did)
    if not did:
        print("Creating the sample dashboard…")
        dashboard, _ = _scripts()
        dashboard.set_currency("USD")
        notebook_id = w.workspace.get_status(path).object_id
        definition = dashboard.build("demo", "value", f"{host}/editor/notebooks/{notebook_id}")
        for ds in definition["datasets"]:
            ds.update(catalog=catalog, schema=schema)
        body = dict(display_name=f"Next Dollar · Sample budget review ({key[:6]})",
                    serialized_dashboard=json.dumps(definition), warehouse_id=wh.id,
                    parent_path=f"/Users/{w.current_user.me().user_name}")
        did = w.api_client.do("POST", api, body=body)["dashboard_id"]
    url = f"{host}/dashboardsv3/{did}/published"
    if not reused:
        remember("dashboard", did, url)
    if state.get("published") == did:
        # An owner can explicitly unpublish a dashboard. Do not undo that decision on rerun.
        try:
            w.lakeview.get_published(did)
        except NotFound as exc:
            raise ValueError("This sample dashboard was unpublished. Republish it from your workspace home.") from exc
    else:
        w.api_client.do("POST", f"{api}/{did}/published", body={"warehouse_id": wh.id, "embed_credentials": False})
        remember("published", did, url)
    return dict(schema=cs, dashboard_id=did, url=url, reused=reused)
