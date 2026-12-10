DROP SINK IF EXISTS __RW_SINK_NAME__;

-- MV経由で消費する: 同一ソースを複数ジョブが直接参照するとNATS consumer(durable)が複数に分裂し、メッセージが片方にだけ届くため
CREATE SINK IF NOT EXISTS __RW_SINK_NAME__
FROM __RW_MV_NAME__
WITH (
    connector = 'iceberg',
    type = 'append-only',
    force_append_only = 'true',
    catalog.type = 'rest',
    catalog.name = 'default',
    catalog.uri = 'http://seaweedfs-s3.__NAMESPACE__.svc.cluster.local:8181',
    catalog.rest.sigv4_enabled = 'true',
    catalog.rest.signing_region = '__S3_REGION__',
    catalog.rest.signing_name = 's3',
    warehouse.path = 's3://__TABLE_BUCKET__',
    s3.endpoint = 'http://seaweedfs-s3.__NAMESPACE__.svc.cluster.local:8333',
    s3.region = '__S3_REGION__',
    s3.access.key = '__S3_ACCESS_KEY__',
    s3.secret.key = '__S3_SECRET_KEY__',
    s3.path.style.access = 'true',
    database.name = '__ICEBERG_NAMESPACE__',
    table.name = '__ICEBERG_TABLE__',
    create_table_if_not_exists = 'true'
);
