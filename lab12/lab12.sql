-- Практическая работа № 12. Транзакции, конкурентный доступ и блокировки.
-- Усачев И.А., группа ИНБО-21-23. Работа общая, вариант по курсу 8.
BEGIN;

CREATE TABLE IF NOT EXISTS lab.inventory (
    product_id text PRIMARY KEY REFERENCES olist.products (product_id),
    qty integer NOT NULL CHECK (qty >= 0),
    version integer NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS lab.inventory_movements (
    movement_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id text NOT NULL REFERENCES lab.inventory (product_id),
    delta integer NOT NULL CHECK (delta <> 0)
);

-- Сто наиболее частых товаров по строкам заказов. При равенстве сравниваем ключи.
INSERT INTO lab.inventory (product_id, qty)
SELECT product_id, 10
FROM olist.order_items
GROUP BY product_id
ORDER BY count(*) DESC, product_id COLLATE "C"
LIMIT 100
ON CONFLICT (product_id) DO NOTHING;

COMMIT;

-- Два реальных товара для сеансов A и B.
SELECT i.product_id, count(*) AS item_rows, i.qty, i.version
FROM lab.inventory AS i
JOIN olist.order_items AS oi USING (product_id)
GROUP BY i.product_id
ORDER BY item_rows DESC, i.product_id COLLATE "C"
LIMIT 2;

-- Безопасное резервирование. RETURNING возвращает строку только при списании.
-- Этот одиночный пример откатываем. Конкурентный опыт выполняют сеансы A и B.
BEGIN;
UPDATE lab.inventory
SET qty = qty - 1, version = version + 1
WHERE product_id = 'aca2eb7d00ea1a7b8ebd4e68314663af' AND qty > 0
RETURNING product_id, qty AS remaining_qty, version;
ROLLBACK;
