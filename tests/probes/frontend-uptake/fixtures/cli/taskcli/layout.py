"""Column layout for the plain-text task listing."""

WIDTHS = {"id": 4, "title": 40, "state": 6}


def pad(text, width):
    text = str(text)
    return text[:width].ljust(width)


def format_row(task):
    state = "done" if task.get("done") else "open"
    return " ".join([pad(task["id"], WIDTHS["id"]), pad(task["title"], WIDTHS["title"]), pad(state, WIDTHS["state"])])


def format_header():
    return " ".join(pad(k, w) for k, w in WIDTHS.items())
