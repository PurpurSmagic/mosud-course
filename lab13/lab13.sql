-- Практическая работа № 13. Индексы и физический доступ к данным.
-- Усачев И.А., группа ИНБО-21-23, вариант 8. Поиск клиентов по LOWER(customer_city).
BEGIN;

-- Удаляем только индексы этого эксперимента. Показываем исходные индексы таблицы.
DROP INDEX IF EXISTS olist.lab13_customers_state_idx;
DROP INDEX IF EXISTS olist.lab13_customers_lower_city_idx;
SELECT indexname, indexdef
FROM pg_indexes
WHERE schemaname = 'olist' AND tablename = 'customers'
ORDER BY indexname;
ANALYZE olist.customers;

-- Сколько строк подходит под каждый фильтр?
SELECT count(*) AS total_rows,
       count(*) FILTER (WHERE customer_state = 'PE') AS pe_rows,
       count(*) FILTER (WHERE customer_state = 'PE'
                        AND lower(customer_city) = lower('BEZERROS')) AS target_rows,
       count(*) FILTER (WHERE customer_state IN ('SP', 'RJ', 'MG')
                        AND lower(customer_city) >= 'a') AS broad_rows
FROM olist.customers;

-- Строки результата для показа. Сортировка нужна только для их вывода.
SELECT customer_id, customer_city, customer_state
FROM olist.customers
WHERE customer_state = 'PE' AND lower(customer_city) = lower('BEZERROS')
ORDER BY customer_id;

-- План 1. Редкий город и штат, исходный набор индексов.
EXPLAIN (ANALYZE, BUFFERS)
SELECT customer_id, customer_city, customer_state
FROM olist.customers
WHERE customer_state = 'PE' AND lower(customer_city) = lower('BEZERROS');

-- План 2. B-tree по штату отбирает кандидатов для проверки города.
CREATE INDEX lab13_customers_state_idx ON olist.customers (customer_state);
ANALYZE olist.customers;

EXPLAIN (ANALYZE, BUFFERS)
SELECT customer_id, customer_city, customer_state
FROM olist.customers
WHERE customer_state = 'PE' AND lower(customer_city) = lower('BEZERROS');

-- План 3. Второй B-tree хранит вычисленное значение LOWER(customer_city).
CREATE INDEX lab13_customers_lower_city_idx ON olist.customers (lower(customer_city));
ANALYZE olist.customers;

EXPLAIN (ANALYZE, BUFFERS)
SELECT customer_id, customer_city, customer_state
FROM olist.customers
WHERE customer_state = 'PE' AND lower(customer_city) = lower('BEZERROS');

-- План 4. Те же колонки, но три крупных штата и широкий диапазон названий.
-- Оба индекса доступны. Способ сканирования выбирает сам PostgreSQL.
EXPLAIN (ANALYZE, BUFFERS)
SELECT customer_id, customer_city, customer_state
FROM olist.customers
WHERE customer_state IN ('SP', 'RJ', 'MG') AND lower(customer_city) >= 'a';

SELECT idx::text AS index_name, pg_relation_size(idx) AS size_bytes,
       pg_size_pretty(pg_relation_size(idx)) AS index_size
FROM (VALUES ('olist.lab13_customers_state_idx'::regclass),
             ('olist.lab13_customers_lower_city_idx'::regclass)) AS indexes(idx)
ORDER BY size_bytes;

-- Для воспроизведения индексы создавались следующими командами:
-- CREATE INDEX lab13_customers_state_idx ON olist.customers (customer_state);
-- CREATE INDEX lab13_customers_lower_city_idx ON olist.customers (lower(customer_city));
DROP INDEX IF EXISTS olist.lab13_customers_state_idx;
DROP INDEX IF EXISTS olist.lab13_customers_lower_city_idx;

SELECT indexname AS remaining_index
FROM pg_indexes
WHERE schemaname = 'olist' AND tablename = 'customers'
ORDER BY indexname;
COMMIT;
