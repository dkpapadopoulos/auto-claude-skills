import sys

from taskcli import store
from taskcli.components import banner, render_table


def run(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    tasks = store.load()
    cmd = argv[0] if argv else "list"
    if cmd == "add":
        tasks.append({"id": len(tasks) + 1, "title": " ".join(argv[1:]), "done": False})
        store.save(tasks)
    elif cmd == "done":
        for t in tasks:
            if str(t["id"]) == argv[1]:
                t["done"] = True
        store.save(tasks)
    else:
        print(banner(len(tasks)))
        print(render_table(tasks))
    return 0
