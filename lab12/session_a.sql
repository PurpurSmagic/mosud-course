-- Сеанс A. В двух окнах psql запускайте блоки по общим номерам из обоих файлов.
-- Команда \gset выполняет запрос и сохраняет его результат в переменные psql.

-- [01] Подготовка. Сохранить исходные остатки и версии до первого изменения.
\set p1 aca2eb7d00ea1a7b8ebd4e68314663af
\set p2 99a4788cb24856965c36a24e339b6058
SELECT pg_backend_pid() AS pid_a;
SELECT pg_advisory_lock(12, 12);
CREATE TEMP TABLE lab12_before AS
SELECT product_id, qty, version FROM lab.inventory WHERE product_id IN (:'p1', :'p2');
TABLE lab12_before;

-- [03] Потерянное обновление. Начать с 10. Прочитать и вычислить константу, ожидать B.
UPDATE lab.inventory SET qty = 10 WHERE product_id = :'p1';
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT qty AS seen, qty - 1 AS next_qty FROM lab.inventory WHERE product_id = :'p1' \gset
SELECT :seen AS read_qty, :next_qty AS computed_qty;

-- [05] После чтения B записать свою константу и зафиксировать.
UPDATE lab.inventory SET qty = :next_qty WHERE product_id = :'p1' RETURNING qty;
COMMIT;

-- [07] Блокировка строки. Начать с 10. Удерживать строку до шага 10.
UPDATE lab.inventory SET qty = 10 WHERE product_id = :'p1';
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT qty FROM lab.inventory WHERE product_id = :'p1' FOR UPDATE;

-- [09] Пока B ожидает на шаге 08, проверить, что именно A блокирует B.
SELECT EXISTS (
    SELECT 1 FROM pg_stat_activity
    WHERE datname = current_database() AND application_name = 'mosud_lab12_b'
      AND pg_backend_pid() = ANY(pg_blocking_pids(pid))
) AS b_waits_for_a;

-- [10] Списать единицу и освободить строку. Теперь запрос B вернёт 9.
UPDATE lab.inventory SET qty = qty - 1 WHERE product_id = :'p1' RETURNING qty;
COMMIT;

-- [12] Атомарное резервирование. Оставить одну единицу и занять её в A.
UPDATE lab.inventory SET qty = 1 WHERE product_id = :'p1';
BEGIN ISOLATION LEVEL READ COMMITTED;
UPDATE lab.inventory SET qty = qty - 1, version = version + 1
WHERE product_id = :'p1' AND qty > 0 RETURNING qty AS remaining_qty;

-- [14] После запуска конкурирующего UPDATE в B зафиксировать резервирование A.
COMMIT;

-- [16] READ COMMITTED. Прочитать исходные 10, оставить транзакцию открытой.
UPDATE lab.inventory SET qty = 10 WHERE product_id = :'p1';
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT qty AS first_read FROM lab.inventory WHERE product_id = :'p1';

-- [18] После COMMIT в B повторить тот же SELECT в той же транзакции.
SELECT qty AS second_read FROM lab.inventory WHERE product_id = :'p1';
COMMIT;

-- [19] REPEATABLE READ. Снова начать с 10 и получить первый снимок.
UPDATE lab.inventory SET qty = 10 WHERE product_id = :'p1';
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT qty AS first_read FROM lab.inventory WHERE product_id = :'p1';

-- [21] Прочитать после COMMIT в B, затем ещё раз за пределами транзакции A.
SELECT qty AS second_read FROM lab.inventory WHERE product_id = :'p1';
COMMIT;
SELECT qty AS after_commit FROM lab.inventory WHERE product_id = :'p1';

-- [22] Фантом. Запомнить число списаний по товару, ожидать вставку B.
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT count(*) AS first_count FROM lab.inventory_movements
WHERE product_id = :'p1' AND delta = -1 \gset
SELECT :first_count AS first_count;

-- [24] Повторить COUNT с тем же условием после COMMIT в B.
SELECT count(*) AS second_count, count(*) - :first_count AS new_rows
FROM lab.inventory_movements WHERE product_id = :'p1' AND delta = -1;
COMMIT;

-- [25] Взаимная блокировка. A занимает первый товар.
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT product_id FROM lab.inventory WHERE product_id = :'p1' FOR UPDATE;

-- [28] Пока B ждёт первый товар, запросить второй. Возможна ошибка 40P01 в A или B.
\set ON_ERROR_STOP off
SELECT product_id FROM lab.inventory WHERE product_id = :'p2' FOR UPDATE;
\echo SQLSTATE :SQLSTATE
\set ON_ERROR_STOP on

-- [29] Завершить транзакцию A после того, как оба запроса вернули управление.
ROLLBACK;

-- [31] SERIALIZABLE. Установить 10, открыть транзакцию и прочитать строку.
UPDATE lab.inventory SET qty = 10 WHERE product_id = :'p1';
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT qty AS first_read FROM lab.inventory WHERE product_id = :'p1';

-- [33] После фиксации B попытаться списать единицу по старому снимку.
\set ON_ERROR_STOP off
UPDATE lab.inventory SET qty = qty - 1, version = version + 1
WHERE product_id = :'p1' AND qty > 0 RETURNING qty;
\set reserve_state :SQLSTATE
\echo SQLSTATE :reserve_state
\set ON_ERROR_STOP on

-- [34] При 40001 откатить неудачную попытку и повторить всю операцию с новым снимком.
ROLLBACK;
SELECT :'reserve_state' = '40001' AS retry \gset
\if :retry
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT qty AS retry_read FROM lab.inventory WHERE product_id = :'p1';
UPDATE lab.inventory SET qty = qty - 1, version = version + 1
WHERE product_id = :'p1' AND qty > 0 RETURNING qty AS after_retry;
COMMIT;
\endif

-- [36] После очистки B вернуть сохранённые значения и сверить обе строки.
BEGIN;
UPDATE lab.inventory AS i SET qty = saved.qty, version = saved.version
FROM lab12_before AS saved
WHERE i.product_id = saved.product_id
  AND (i.qty, i.version) IS DISTINCT FROM (saved.qty, saved.version);
SELECT count(*) AS restored_products FROM lab12_before AS saved
JOIN lab.inventory AS i USING (product_id)
WHERE (i.qty, i.version) = (saved.qty, saved.version);
COMMIT;
DROP TABLE lab12_before;
SELECT pg_advisory_unlock(12, 12);
