{#-
  Fails for every non-null value that does not match a regular expression.
  Used to prove the key repairs in staging actually happened: if a legacy
  C##### customer id slips through normalisation, this test names it.
-#}
{% test matches_pattern(model, column_name, pattern) %}

select {{ column_name }} as offending_value, count(*) as n_rows
from {{ model }}
where {{ column_name }} is not null
  and not ({{ column_name }} rlike '{{ pattern }}')
group by 1

{% endtest %}
