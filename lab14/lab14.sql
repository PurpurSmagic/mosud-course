-- Практическая работа № 14. EXPLAIN ANALYZE и оптимизация запросов.
-- Усачев И.А., группа ИНБО-21-23, вариант 8. Десять самых дорогих позиций.
BEGIN ISOLATION LEVEL REPEATABLE READ;

-- Обе формы читают один снимок Olist. Статистика актуальна перед первым планом.
ANALYZE olist.order_items, olist.products;

-- 1. Исходная форма. Присоединяем категорию ко всем позициям с известной ценой,
-- затем сортируем по цене и выбираем первые десять. Доставку в цену не включаем.
CREATE TEMP VIEW lab14_original AS
SELECT i.order_id, i.order_item_id, i.product_id, i.price, p.product_category_name
FROM olist.order_items AS i
JOIN olist.products AS p ON p.product_id = i.product_id
WHERE i.price IS NOT NULL
ORDER BY i.price DESC, i.order_id, i.order_item_id
LIMIT 10;

-- План 1. Сколько строк прошло через соединение перед сортировкой?
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM lab14_original;
CREATE TEMP TABLE lab14_original_rows ON COMMIT DROP AS TABLE lab14_original;

-- 2. Сначала выбираем десять позиций. Внешний ключ и PK каталога гарантируют
-- каждой позиции ровно один товар. Поэтому JOIN сохраняет выбранную десятку.
CREATE TEMP VIEW lab14_optimized AS
SELECT t.order_id, t.order_item_id, t.product_id, t.price, p.product_category_name
FROM (
    SELECT order_id, order_item_id, product_id, price
    FROM olist.order_items
    WHERE price IS NOT NULL
    ORDER BY price DESC, order_id, order_item_id
    LIMIT 10
) AS t
JOIN olist.products AS p ON p.product_id = t.product_id
ORDER BY t.price DESC, t.order_id, t.order_item_id;

-- План 2. Измеряем эффект раннего LIMIT, пока есть только штатные индексы.
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM lab14_optimized;

-- 3. Один B-tree повторяет весь ORDER BY, включая два ключа при равных ценах.
CREATE INDEX lab14_items_price_order_idx
    ON olist.order_items (price DESC, order_id, order_item_id)
    WHERE price IS NOT NULL;

-- План 3. Проверяем, сколько строк индекс отдаёт узлу Limit.
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM lab14_optimized;
CREATE TEMP TABLE lab14_optimized_rows ON COMMIT DROP AS TABLE lab14_optimized;

-- Итоговая десятка, именно в порядке ранжирования.
SELECT price, order_id, order_item_id, product_id, product_category_name
FROM lab14_optimized_rows
ORDER BY price DESC, order_id, order_item_id;

-- 4. Сравниваем все пять столбцов с сохранённым результатом исходного плана.
-- Первичный ключ позиции входит в вывод, поэтому строки уникальны.
CREATE TEMP VIEW lab14_differences AS
WITH only_original AS (
    SELECT * FROM lab14_original_rows
    EXCEPT
    SELECT * FROM lab14_optimized_rows
), only_optimized AS (
    SELECT * FROM lab14_optimized_rows
    EXCEPT
    SELECT * FROM lab14_original_rows
)
SELECT (SELECT count(*) FROM lab14_original_rows) AS original_rows,
       (SELECT count(*) FROM lab14_optimized_rows) AS optimized_rows,
       (SELECT count(*) FROM only_original) AS only_original,
       (SELECT count(*) FROM only_optimized) AS only_optimized;

SELECT * FROM lab14_differences;

DO $check$
BEGIN
    IF EXISTS (SELECT FROM lab14_differences
               WHERE only_original <> 0 OR only_optimized <> 0 OR original_rows <> optimized_rows) THEN
        RAISE EXCEPTION 'Результаты двух форм Top-N различаются';
    END IF;
END
$check$;

-- Откат удаляет учебный индекс и временные объекты, созданные в этом запуске.
ROLLBACK;
