from taskcli import layout


def render_table(tasks):
    lines = [layout.format_header()]
    lines.extend(layout.format_row(t) for t in tasks)
    return "\n".join(lines)
