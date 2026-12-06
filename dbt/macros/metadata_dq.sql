{#-
  Generic test: every row must satisfy all data-quality rules of a dataset that are
  defined in config/datasets.yml (via the meta_dq_rules seed).

  Usage in a schema file:
      data_tests:
        - metadata_dq:
            arguments: {dataset: bhavcopy_cm, severity_level: error}
        - metadata_dq:
            name: dq_rules_warn
            arguments: {dataset: bhavcopy_cm, severity_level: warn}
            config: {severity: warn}

  The test returns the rows that FAIL a rule, tagged with the rule name. `severity_level`
  selects which rules from the metadata to apply (it is not dbt's `severity` config).
-#}
{% test metadata_dq(model, dataset, severity_level='error') %}
  {%- do ref('meta_dq_rules') -%}
  {%- if execute -%}
    {%- set rules = run_query(
        "select rule_name, rule_expr from " ~ ref('meta_dq_rules') ~
        " where dataset = '" ~ dataset ~ "' and severity = '" ~ severity_level ~ "'") -%}
    {%- if rules.rows | length == 0 -%}
      select * from {{ model }} where 1 = 0
    {%- else -%}
      {%- for r in rules.rows %}
      select '{{ r['rule_name'] }}' as failed_rule, t.*
      from {{ model }} t
      where not coalesce(({{ r['rule_expr'] }}), false)
      {{ "union all" if not loop.last }}
      {%- endfor %}
    {%- endif -%}
  {%- else -%}
    select 1 where false
  {%- endif -%}
{% endtest %}
