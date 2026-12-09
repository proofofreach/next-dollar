-- Bronze: the raw Criteo file as delivered, with an explicit schema and load metadata.
-- Double-brace placeholders are job parameters; each becomes a SQL string literal. Tables are named relative to the schema set here.
use identifier({{catalog}} || '.' || {{schema}});

create or replace table impressions_bronze
comment 'Criteo Attribution Modeling for Bidding dataset, raw. Source: huggingface.co/datasets/criteo/criteo-attribution-dataset (CC BY-NC-SA 4.0). Diemert et al. 2017.'
as
select *, _metadata.file_path as source_file, current_timestamp() as loaded_at
from read_files(
  '/Volumes/' || {{catalog}} || '/' || {{schema}} || '/raw/criteo_attribution_dataset.tsv.gz',
  format => 'csv', sep => '\t', header => true,
  schema => 'timestamp BIGINT, uid BIGINT, campaign BIGINT, conversion INT, conversion_timestamp BIGINT, conversion_id BIGINT, attribution INT, click INT, click_pos INT, click_nb INT, cost DOUBLE, cpo DOUBLE, time_since_last_click BIGINT, cat1 BIGINT, cat2 BIGINT, cat3 BIGINT, cat4 BIGINT, cat5 BIGINT, cat6 BIGINT, cat7 BIGINT, cat8 BIGINT, cat9 BIGINT'
);
