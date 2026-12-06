{#-
  Builds the staging select list for a dataset from the meta_columns seed
  (generated from config/datasets.yml by scripts/sync_metadata_to_seeds.py).

  - Source columns are QUOTED, so mixed-case names such as "Source" resolve correctly in Postgres.
  - Output names are lower-cased, so every model downstream can use plain unquoted names.
  - A non-empty `transform` replaces the column expression (it may reference raw column names).
  - `do ref(...)` registers the dependency at parse time, because the real ref() below only runs
    inside `if execute`; without it dbt would not know that the seed must be built first.
-#}
{% macro stg_select(dataset) %}
  {%- do ref('meta_columns') -%}
  {%- if execute -%}
    {%- set q -%}
      select target_col, coalesce(transform, '') as transform
      from {{ ref('meta_columns') }}
      where dataset = '{{ dataset }}' and in_staging = true
      order by ordinal
    {%- endset -%}
    {%- set rows = run_query(q) -%}
    {%- if rows.rows | length == 0 -%}
      {{ exceptions.raise_compiler_error("meta_columns has no staging columns for dataset '" ~ dataset ~ "'. Run: python scripts/sync_metadata_to_seeds.py && dbt seed") }}
    {%- endif -%}
    {%- for r in rows.rows %}
      {% if r['transform'] != '' %}{{ r['transform'] }}{% else %}{{ adapter.quote(r['target_col']) }}{% endif %} as {{ r['target_col'] | lower }}{{ "," if not loop.last }}
    {%- endfor %}
  {%- else -%}
    1 as placeholder
  {%- endif -%}
{% endmacro %}
