-- Практическая работа № 11. Представления, CTE и рекурсивные запросы.
-- Усачев И.А., группа ИНБО-21-23, вариант 8. Корневой штат PE.
BEGIN ISOLATION LEVEL REPEATABLE READ;

-- 1. Одна строка на заказ. Сначала сворачиваем позиции, затем присоединяем заказ.
CREATE OR REPLACE VIEW lab.v_order_summary AS
SELECT o.order_id, c.customer_state, o.order_purchase_timestamp,
       COALESCE(i.item_count, 0) AS item_count,
       CASE WHEN i.item_count IS NULL THEN 0 ELSE i.order_amount END AS order_amount
FROM olist.orders AS o
JOIN olist.customers AS c ON c.customer_id = o.customer_id
LEFT JOIN (
    SELECT order_id, count(*) AS item_count, sum(price + freight_value) AS order_amount
    FROM olist.order_items
    GROUP BY order_id
) AS i ON i.order_id = o.order_id;

SELECT (SELECT count(*) FROM olist.orders) AS source_orders,
       count(*) AS summary_rows, count(DISTINCT order_id) AS distinct_orders,
       count(*) FILTER (WHERE item_count = 0) AS orders_without_items,
       sum(item_count) AS total_items, sum(order_amount) AS total_amount
FROM lab.v_order_summary;

-- 2. Месячная стоимость заказов с доставкой, по дате оформления и штату покупателя.
CREATE MATERIALIZED VIEW IF NOT EXISTS lab.mv_monthly_state_sales AS
SELECT date_trunc('month', order_purchase_timestamp)::date AS month,
       customer_state, count(*) AS order_count, sum(order_amount) AS sales_amount
FROM lab.v_order_summary
GROUP BY date_trunc('month', order_purchase_timestamp)::date, customer_state
WITH NO DATA;

REFRESH MATERIALIZED VIEW lab.mv_monthly_state_sales;

SELECT count(*) AS month_state_groups, sum(order_count) AS orders,
       sum(sales_amount) AS total_amount
FROM lab.mv_monthly_state_sales;

-- 3. Какую долю месячной суммы даёт PE и какое место он занимает среди штатов?
WITH country_months AS (
    SELECT month, sum(order_count) AS country_orders, sum(sales_amount) AS country_amount
    FROM lab.mv_monthly_state_sales
    GROUP BY month
), indicators AS (
    SELECT s.month, s.customer_state, s.order_count, s.sales_amount,
           s.sales_amount / NULLIF(s.order_count, 0) AS state_avg_order,
           c.country_amount / NULLIF(c.country_orders, 0) AS country_avg_order,
           100 * s.sales_amount / NULLIF(c.country_amount, 0) AS share_pct
    FROM lab.mv_monthly_state_sales AS s
    JOIN country_months AS c ON c.month = s.month
), ranked_states AS (
    SELECT i.*, dense_rank() OVER (PARTITION BY month ORDER BY sales_amount DESC) AS sales_rank
    FROM indicators AS i
)
SELECT month, order_count, sales_amount,
       round(state_avg_order, 2) AS pe_avg_order, round(country_avg_order, 2) AS br_avg_order,
       round(share_pct, 2) AS share_pct, sales_rank
FROM ranked_states
WHERE customer_state = 'PE'
ORDER BY month;

-- 4. Иерархия BR → штат → город по фактическим записям клиентов.
CREATE TABLE IF NOT EXISTS lab.geo_tree (
    node_id text PRIMARY KEY,
    parent_id text REFERENCES lab.geo_tree (node_id),
    node_type text NOT NULL CHECK (node_type IN ('country', 'state', 'city')),
    node_name text NOT NULL
);

TRUNCATE lab.geo_tree;
INSERT INTO lab.geo_tree (node_id, parent_id, node_type, node_name)
VALUES ('BR', NULL, 'country', 'Brazil');

INSERT INTO lab.geo_tree (node_id, parent_id, node_type, node_name)
SELECT DISTINCT 'ST:' || customer_state, 'BR', 'state', customer_state
FROM olist.customers
WHERE btrim(customer_state) <> '';

WITH city_counts AS (
    SELECT customer_state, customer_city, count(*) AS customers
    FROM olist.customers
    WHERE btrim(customer_state) <> '' AND btrim(customer_city) <> ''
    GROUP BY customer_state, customer_city
), ranked_cities AS (
    SELECT customer_state, customer_city,
           row_number() OVER (PARTITION BY customer_state
                              ORDER BY customers DESC, customer_city COLLATE "C") AS place
    FROM city_counts
)
INSERT INTO lab.geo_tree (node_id, parent_id, node_type, node_name)
SELECT 'CT:' || customer_state || ':' || customer_city, 'ST:' || customer_state,
       'city', customer_city
FROM ranked_cities
WHERE place <= 20;

SELECT node_type, count(*) AS nodes
FROM lab.geo_tree
GROUP BY node_type
ORDER BY CASE node_type WHEN 'country' THEN 0 WHEN 'state' THEN 1 ELSE 2 END;

-- 5. Поддерево штата PE. На каждом шаге добавляем ребёнка к пути от корня.
WITH RECURSIVE subtree AS (
    SELECT 0 AS depth, node_id, ARRAY[node_id] AS path, node_name
    FROM lab.geo_tree
    WHERE node_id = 'ST:PE'
    UNION ALL
    SELECT s.depth + 1, child.node_id, s.path || child.node_id, child.node_name
    FROM subtree AS s
    JOIN lab.geo_tree AS child ON child.parent_id = s.node_id
    WHERE NOT (child.node_id = ANY(s.path))
)
SELECT depth, node_id, path, node_name
FROM subtree
ORDER BY depth, node_id COLLATE "C";

-- 6. Обратный обход от Ресифи. На каждом шаге ищем родителя текущего узла.
WITH RECURSIVE ancestors AS (
    SELECT 0 AS depth, node_id, parent_id, ARRAY[node_id] AS path, node_name
    FROM lab.geo_tree
    WHERE node_id = 'CT:PE:recife'
    UNION ALL
    SELECT a.depth + 1, parent.node_id, parent.parent_id, a.path || parent.node_id, parent.node_name
    FROM ancestors AS a
    JOIN lab.geo_tree AS parent ON parent.node_id = a.parent_id
    WHERE NOT (parent.node_id = ANY(a.path))
)
SELECT depth, node_id, path, node_name
FROM ancestors
ORDER BY depth;

-- 7. Запускаем обход от всех штатов. Стартовая строка даёт 0 потомков штату без городов.
WITH RECURSIVE descendants AS (
    SELECT node_id AS state_id, node_id, 0 AS depth
    FROM lab.geo_tree
    WHERE node_type = 'state'
    UNION ALL
    SELECT d.state_id, child.node_id, d.depth + 1
    FROM descendants AS d
    JOIN lab.geo_tree AS child ON child.parent_id = d.node_id
)
SELECT state_id, count(*) FILTER (WHERE depth > 0) AS descendant_count
FROM descendants
GROUP BY state_id
ORDER BY state_id;

-- 8*. Замыкаем путь только во временной копии. Показываем повтор и останавливаем ветвь.
CREATE TEMP TABLE lab11_geo_cycle ON COMMIT DROP AS TABLE lab.geo_tree;
UPDATE lab11_geo_cycle SET parent_id = 'ST:PE' WHERE node_id = 'BR';

WITH RECURSIVE cycle_walk AS (
    SELECT 0 AS depth, node_id, parent_id, ARRAY[node_id] AS path, false AS is_cycle
    FROM lab11_geo_cycle
    WHERE node_id = 'ST:PE'
    UNION ALL
    SELECT w.depth + 1, parent.node_id, parent.parent_id, w.path || parent.node_id,
           parent.node_id = ANY(w.path)
    FROM cycle_walk AS w
    JOIN lab11_geo_cycle AS parent ON parent.node_id = w.parent_id
    WHERE NOT w.is_cycle
)
SELECT depth, node_id, path, is_cycle
FROM cycle_walk
ORDER BY depth;

COMMIT;
