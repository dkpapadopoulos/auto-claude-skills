import json
import os

PATH = os.path.expanduser("~/.taskcli.json")


def load():
    if not os.path.exists(PATH):
        return []
    with open(PATH) as f:
        return json.load(f)


def save(tasks):
    with open(PATH, "w") as f:
        json.dump(tasks, f)
