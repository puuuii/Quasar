DROP SOURCE IF EXISTS __RW_SOURCE_NAME__ CASCADE;

CREATE SOURCE __RW_SOURCE_NAME__ (
    id INT,
    message VARCHAR,
    created_at TIMESTAMP
)
WITH (
    connector = 'nats',
    server_url = 'nats://nats.__NAMESPACE__.svc.cluster.local:4222',
    subject = '__NATS_SUBJECT__',
    stream = '__NATS_STREAM_NAME__',
    connect_mode = 'plain',
    consumer.durable_name = '__NATS_CONSUMER_NAME__'
)
FORMAT PLAIN ENCODE JSON;
