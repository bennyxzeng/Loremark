"""Stop before accepting even syntactically complete length-limited answers."""


class OutputLimit(RuntimeError):
    def __init__(self, answer, *, metadata=None):
        super().__init__("Suspected max_tokens truncation. Check input window and output limit.")
        self.answer = answer if isinstance(answer, str) else ""
        self.metadata = metadata


def check_length(data, answer):
    for key in ("stop_reason", "finish_reason", "terminal_reason", "reason"):
        if str(data.get(key)).lower() in ("max_tokens", "length", "max_output_tokens", "max_completion_tokens"):
            raise OutputLimit(answer)
