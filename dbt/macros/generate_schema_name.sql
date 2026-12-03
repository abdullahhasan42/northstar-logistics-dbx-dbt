{% macro generate_schema_name(custom_schema_name, node) -%}
    {#-
      Schema routing for Northstar. One rule per target, written out so nobody
      has to guess where a model lands.

        prod  (target.schema = dbt)      ->  dbt_staging, dbt_marts, dbt_snapshots, dbt_seeds
        dev   (target.schema = <prefix>) ->  <prefix>_staging, <prefix>_marts, ...
                                             (prefix comes from DBT_DEV_SCHEMA, so each
                                             developer gets a private sandbox)
        ci                               ->  everything in the one dbt_ci schema, which the
                                             workflow can drop after the run

      Prod and dev share the "<base>_<custom>" rule on purpose: the only thing
      separating them is the base schema in the profile. The Databricks Jobs dbt
      task generates its own profile with schema "dbt", which lands on the prod
      layout without needing a target called prod.
    -#}
    {%- if target.name == 'ci' -%}
        {{ target.schema }}
    {%- elif custom_schema_name is none -%}
        {{ target.schema }}
    {%- else -%}
        {{ target.schema }}_{{ custom_schema_name | trim }}
    {%- endif -%}
{%- endmacro %}
