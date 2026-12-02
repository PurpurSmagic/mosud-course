"""Исполнить пронумерованные блоки двух файлов в двух постоянных сеансах psql."""

import os
from pathlib import Path
import re
import subprocess
import time


HERE = Path(__file__).resolve().parent
END = "__LAB12_END__"


class Session:
    def __init__(self, name):
        self.name = name
        self.pending = False
        self.process = subprocess.Popen(
            ["psql", "-X", "-w", "-A", "-P", "footer=off", "-P", "pager=off",
             "-v", "VERBOSITY=verbose"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, encoding="utf-8", errors="replace",
            env={**os.environ, "PGCLIENTENCODING": "UTF8",
                 "PGOPTIONS": os.environ.get("PGOPTIONS", "")
                 + " -c statement_timeout=15000 -c client_min_messages=error"},
        )

    def send(self, sql):
        self.pending = True
        self.process.stdin.write("\\set ON_ERROR_STOP off\n" + sql + "\n\\echo " + END + " :SQLSTATE\n")
        self.process.stdin.flush()

    def receive(self, allowed=("00000",)):
        lines = []
        for line in self.process.stdout:
            if line.startswith(END + " "):
                self.pending = False
                state = line.split()[1]
                output = "".join(lines).strip()
                # VERBOSITY=verbose включает код также у ошибки в середине блока.
                errors = re.findall(r":\s+([0-9A-Z]{5}):", output)
                if state not in allowed or any(code not in allowed for code in errors):
                    raise RuntimeError(f"Сеанс {self.name}, SQLSTATE {state}\n{output}")
                return state, output
            lines.append(line)
        self.pending = False
        raise RuntimeError(f"Сеанс {self.name} завершился: {''.join(lines)}")

    def close(self):
        self.process.stdin.close()
        try:
            self.process.wait(timeout=20)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        self.process.stdout.close()


def load_steps():
    steps = {}
    for session in ("a", "b"):
        source = (HERE / f"session_{session}.sql").read_text(encoding="utf-8")
        parts = re.split(r"^-- \[(\d+)\] (.+)\n", source, flags=re.MULTILINE)
        for number, title, sql in zip(parts[1::3], parts[2::3], parts[3::3]):
            steps[int(number)] = (session, title, sql.strip())
    return steps


def wait_for_lock(a, query):
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        a.send(query)
        _, output = a.receive()
        if output.splitlines()[-1] == "t":
            return output
        time.sleep(0.05)
    raise RuntimeError("PostgreSQL не подтвердил, что сеанс B ждёт блокировку A")


def run():
    steps = load_steps()
    a = Session("A")
    try:
        b = Session("B")
    except Exception:
        a.close()
        raise
    sessions = {"a": a, "b": b}
    restored = False
    saved = False

    def start(number):
        name, title, sql = steps[number]
        print(f"\n[{number:02}] {name.upper()}. {title}\n{sql}", flush=True)
        sessions[name].send(sql)

    def finish(number, allowed=("00000",)):
        name = steps[number][0]
        state, output = sessions[name].receive(allowed)
        print(f"--- psql {name.upper()}, шаг {number:02} ---\n{output}", flush=True)
        return state, output

    try:
        # Проверяем существенные результаты по строкам настоящего вывода psql (-A).
        expected = {
            3: "10|9", 4: "10|9", 6: "9", 8: "9", 11: "8", 12: "0",
            13: "UPDATE 0", 15: "0", 16: "10", 18: "9", 19: "10",
            21: "second_read\n10\nCOMMIT\nafter_commit\n9", 34: "after_retry\n8",
            35: "DELETE 1", 36: "restored_products\n2",
        }

        def verify(number, output):
            if number in expected and "\n" + expected[number] + "\n" not in "\n" + output + "\n":
                raise RuntimeError(f"Неожиданный результат шага {number}: {output}")

        for number in range(1, 37):
            if number == 9:
                # B ещё занят шагом 08. Ждём реальной блокировки, затем A сделает COMMIT.
                print(f"\n[09] A. {steps[9][1]}\n{steps[9][2]}\n{wait_for_lock(a, steps[9][2])}")
                continue
            if number in (14, 28):
                print(f"\nПроверка ожидания B перед шагом {number}\n{wait_for_lock(a, steps[9][2])}")
            start(number)
            if number in (8, 13, 27):
                continue  # Ответ B читаем после освобождения строки или выявления цикла.
            if number == 28:
                allowed = ("00000", "40P01")
                states = [finish(28, allowed)[0], finish(27, allowed)[0]]
                if sorted(states) != sorted(allowed):
                    raise RuntimeError(f"Ожидался один deadlock, получены SQLSTATE {states}")
                continue
            _, output = finish(number, ("40001",) if number == 33 else ("00000",))
            if number == 1:
                saved = True
                pid_a = re.search(r"pid_a\n(\d+)", output).group(1)
            if number == 2 and pid_a == re.search(r"pid_b\n(\d+)", output).group(1):
                raise RuntimeError("Сеансы должны иметь разные PID")
            if number == 24 and not re.search(r"^\d+\|1$", output, re.MULTILINE):
                raise RuntimeError("Повторный COUNT должен увеличиться на один")
            if number == 36:
                restored = True  # Таблица снимка уже удалена.
            verify(number, output)
            if number in (10, 14):
                waiting_step = {10: 8, 14: 13}[number]
                verify(waiting_step, finish(waiting_step)[1])
    finally:
        try:
            if saved and not restored:
                # Освобождаем обе транзакции даже при ошибке проверки или прерывании.
                pending = [s for s in sessions.values() if s.pending]
                for s in sessions.values():
                    s.send("ROLLBACK;")
                for s in pending:
                    s.receive(("00000", "40P01", "40001", "57014"))
                for s in sessions.values():
                    s.receive()
                for number in (35, 36):
                    start(number)
                    finish(number)
        finally:
            a.close()
            b.close()


if __name__ == "__main__":
    run()
