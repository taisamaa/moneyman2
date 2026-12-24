"""The one error this package raises. The app turns it into an HTTP 400; the package itself knows nothing of HTTP."""


class StatementError(Exception):
    """The file cannot be read as a statement at all (corrupt, password-protected). `message` is safe to show a person."""

    def __init__(self, message: str):
        super().__init__(message)
        self.message = message
