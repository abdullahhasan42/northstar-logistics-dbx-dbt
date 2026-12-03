{#-
  Parsing rules shared by the staging models. The native pipeline repeats the
  same expressions in databricks/src/pipeline/silver.sql; if you change one,
  change the other, or the parity check will tell you.
-#}

{% macro parse_flexible_date(column) -%}
    case
        when {{ column }} rlike '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
            then cast(try_to_timestamp({{ column }}, 'yyyy-MM-dd') as date)
        when {{ column }} rlike '^[0-9]{1,2}/[0-9]{1,2}/[0-9]{4}$'
            then cast(try_to_timestamp({{ column }}, 'M/d/yyyy') as date)
        when {{ column }} rlike '^[0-9]{8}$'
            then cast(try_to_timestamp({{ column }}, 'yyyyMMdd') as date)
    end
{%- endmacro %}


{% macro parse_weight_lbs(column) -%}
    case
        when trim({{ column }}) rlike '^[0-9]+$'
            then cast(trim({{ column }}) as double)
        when lower(trim({{ column }})) rlike '^[0-9]+ *lbs?$'
            then cast(regexp_extract(trim({{ column }}), '^([0-9]+)', 1) as double)
    end
{%- endmacro %}


{% macro normalize_customer_id(column) -%}
    {#- The legacy CRM keyed accounts as C + five digits; the TMS uses CUST- + four. -#}
    case
        when trim({{ column }}) rlike '^CUST-[0-9]{4}$' then trim({{ column }})
        when trim({{ column }}) rlike '^C[0-9]{5}$'
            then concat('CUST-', lpad(cast(cast(substr(trim({{ column }}), 2) as int) as string), 4, '0'))
        else nullif(trim({{ column }}), '')
    end
{%- endmacro %}


{% macro normalize_vehicle_id(column) -%}
    {#- The fuel card vendor drops the dash: VEH001 means VEH-001. -#}
    case
        when trim({{ column }}) rlike '^VEH[0-9]{3}$' then concat('VEH-', substr(trim({{ column }}), 4))
        else nullif(trim({{ column }}), '')
    end
{%- endmacro %}


{% macro state_timezone(state_column) -%}
    case {{ state_column }}
        when 'WA' then 'America/Los_Angeles'
        when 'OR' then 'America/Los_Angeles'
        when 'ID' then 'America/Boise'
        else 'America/Denver'
    end
{%- endmacro %}


{% macro event_ts_to_utc(ts_column, state_column) -%}
    {#-
      ELD units send local time with an offset, partner APIs send UTC with Z,
      and the driver app and manual entries send bare local wall-clock time.
      Bare times take their zone from the state the event happened in.
    -#}
    case
        when {{ ts_column }} rlike '(Z|[+-][0-9]{2}:[0-9]{2})$'
            then try_cast({{ ts_column }} as timestamp)
        when {{ ts_column }} rlike '^[0-9]{4}-[0-9]{2}-[0-9]{2}[ T][0-9]{2}:[0-9]{2}:[0-9]{2}$'
            then to_utc_timestamp(try_cast({{ ts_column }} as timestamp), {{ state_timezone(state_column) }})
    end
{%- endmacro %}
