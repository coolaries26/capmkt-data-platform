{#-
  Data-quality results table.

  dbt only keeps test results in target/run_results.json, which is lost when a pod exits. These two macros,
  wired to on-run-start / on-run-end in dbt_project.yml, write every test and unit-test result of every
  `dbt build` / `dbt test` run into monitoring.dq_test_results, so the history survives and can be queried,
  summarised (dq_latest, dq_daily_summary) and shown in the dashboard.

  dbt_project.yml:
      on-run-start:
        - "{{ create_dq_results_table() }}"
      on-run-end:
        - "{{ store_test_results(results) }}"
-#}

{% macro create_dq_results_table() %}
  {%- if execute -%}
    {%- do run_query("create schema if not exists monitoring") -%}
    {%- do run_query(
        "create table if not exists monitoring.dq_test_results ("
        ~ "run_at timestamptz not null default now(), "
        ~ "invocation_id text not null, "
        ~ "command text, "
        ~ "test_name text not null, "
        ~ "unique_id text not null, "
        ~ "test_type text not null, "
        ~ "tested_model text, "
        ~ "severity text, "
        ~ "status text not null, "
        ~ "failures integer, "
        ~ "execution_seconds numeric(10,3))"
    ) -%}
  {%- endif -%}
{% endmacro %}


{% macro _dq_lit(value) -%}
  {%- if value is none -%}null{%- else -%}'{{ value | string | replace("'", "''") }}'{%- endif -%}
{%- endmacro %}


{% macro store_test_results(results) %}
  {%- if execute and results | length > 0 -%}
    {%- set rows = [] -%}
    {%- for r in results -%}
      {%- set node = r.node -%}
      {%- if node.resource_type in ['test', 'unit_test'] -%}
        {#- the model a test is about: generic tests record it directly, singular tests depend on it, unit tests carry it in tested_node_unique_id -#}
        {%- set tested = none -%}
        {%- if node.resource_type == 'unit_test' and node.tested_node_unique_id is defined and node.tested_node_unique_id -%}
          {%- set tested = node.tested_node_unique_id -%}
        {%- elif node.attached_node is defined and node.attached_node -%}
          {%- set tested = node.attached_node -%}
        {%- elif node.depends_on is defined and node.depends_on.nodes | length > 0 -%}
          {%- set tested = node.depends_on.nodes | first -%}
        {%- endif -%}
        {%- set severity = node.config.severity if node.config is defined and node.config.severity is defined else none -%}
        {%- set failures = r.failures if r.failures is not none else none -%}
        {%- do rows.append(
            "(" ~ _dq_lit(invocation_id) ~ ", " ~ _dq_lit(flags.WHICH) ~ ", " ~ _dq_lit(node.name) ~ ", "
            ~ _dq_lit(node.unique_id) ~ ", " ~ _dq_lit('unit_test' if node.resource_type == 'unit_test' else 'data_test') ~ ", "
            ~ _dq_lit(tested) ~ ", " ~ _dq_lit(severity | lower if severity else none) ~ ", " ~ _dq_lit(r.status | string) ~ ", "
            ~ (failures | string if failures is not none else 'null') ~ ", "
            ~ ((r.execution_time | round(3)) | string if r.execution_time is not none else 'null') ~ ")"
        ) -%}
      {%- endif -%}
    {%- endfor -%}
    {%- if rows | length > 0 -%}
      {%- do run_query(
          "insert into monitoring.dq_test_results "
          ~ "(invocation_id, command, test_name, unique_id, test_type, tested_model, severity, status, failures, execution_seconds) "
          ~ "values " ~ rows | join(", ")
      ) -%}
      {%- do log("dq: stored " ~ (rows | length) ~ " test results in monitoring.dq_test_results", info=True) -%}
    {%- endif -%}
  {%- endif -%}
{% endmacro %}