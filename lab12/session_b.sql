-- Сеанс B. Открыть второе подключение psql к той же базе. Номера общие с A.

-- [02] Сверить PID с первым окном. Имя сеанса нужно для проверки ожидания.
\set p1 aca2eb7d00ea1a7b8ebd4e68314663af
\set p2 99a4788cb24856965c36a24e339b6058
SET application_name = 'mosud_lab12_b';
SELECT pg_backend_pid() AS pid_b;

-- [04] Прочитать до записи A. Сохранить ту же вычисленную константу.
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT qty AS seen, qty - 1 AS next_qty FROM lab.inventory WHERE product_id = :'p1' \gset
SELECT :seen AS read_qty, :next_qty AS computed_qty;

-- [06] После COMMIT в A записать константу B. Два списания дали остаток 9.
UPDATE lab.inventory SET qty = :next_qty WHERE product_id = :'p1' RETURNING qty AS after_lost_update;
COMMIT;

-- [08] Запустить и ожидать. Пока команда ждёт, перейти в A и выполнить шаги 09–10.
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT qty AS locked_qty FROM lab.inventory WHERE product_id = :'p1' FOR UPDATE;

-- [11] Когда B получил строку с остатком 9, списать вторую единицу.
UPDATE lab.inventory SET qty = qty - 1 WHERE product_id = :'p1' RETURNING qty AS after_two_locks;
COMMIT;

-- [13] Попытаться зарезервировать последнюю единицу. Ожидать COMMIT в A на шаге 14.
BEGIN ISOLATION LEVEL READ COMMITTED;
UPDATE lab.inventory SET qty = qty - 1, version = version + 1
WHERE product_id = :'p1' AND qty > 0 RETURNING qty AS remaining_qty;

-- [15] После UPDATE 0 зафиксировать и проверить остаток.
COMMIT;
SELECT qty AS remaining_qty FROM lab.inventory WHERE product_id = :'p1';

-- [17] Между двумя SELECT сеанса A уменьшить остаток и зафиксировать изменение.
BEGIN;
UPDATE lab.inventory SET qty = qty - 1 WHERE product_id = :'p1' RETURNING qty;
COMMIT;

-- [20] Повторить такое же изменение между чтениями A в REPEATABLE READ.
BEGIN;
UPDATE lab.inventory SET qty = qty - 1 WHERE product_id = :'p1' RETURNING qty;
COMMIT;

-- [23] Вставить строку, подходящую под условие A. Сохранить её ключ для очистки.
BEGIN;
INSERT INTO lab.inventory_movements (product_id, delta) VALUES (:'p1', -1)
RETURNING movement_id AS demo_movement \gset
COMMIT;

-- [26] Взаимная блокировка. B занимает второй товар.
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT product_id FROM lab.inventory WHERE product_id = :'p2' FOR UPDATE;

-- [27] Запросить первый товар и ожидать. В окне A запустить шаг 28.
\set ON_ERROR_STOP off
SELECT product_id FROM lab.inventory WHERE product_id = :'p1' FOR UPDATE;
\echo SQLSTATE :SQLSTATE
\set ON_ERROR_STOP on

-- [30] После ответа PostgreSQL завершить транзакцию B.
ROLLBACK;

-- [32] Успеть зарезервировать единицу и зафиксировать после чтения A.
BEGIN ISOLATION LEVEL SERIALIZABLE;
UPDATE lab.inventory SET qty = qty - 1, version = version + 1
WHERE product_id = :'p1' AND qty > 0 RETURNING qty;
COMMIT;

-- [35] Удалить только движение, добавленное этим сеансом.
\if :{?demo_movement}
DELETE FROM lab.inventory_movements WHERE movement_id = :demo_movement;
\endif
