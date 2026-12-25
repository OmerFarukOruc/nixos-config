"""Secret redaction for the text session-digest prints."""
import re

ANSI_COLOR = re.compile(r"(?:\x1b|(?<!\\)\\+u001b)\[[0-9;]*m")
# A word start, or the place after an escape such as \n in JSON or source text, whose letter would hide it from \b.
WORD_START = r"(?:\b|(?<=\\[bfnrt])|(?<=\\u[0-9a-f]{4}))"
SECRET_PATTERNS = [
    re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\Z)", re.DOTALL),
    re.compile(WORD_START + r"(?:gh[pousr]_[A-Za-z0-9]{8,}|github_pat_[A-Za-z0-9_]{8,}|glpat-[A-Za-z0-9_-]{8,}|npm_[A-Za-z0-9]{8,})"),
    re.compile(WORD_START + r"(?:sk-[A-Za-z0-9_-]{12,}|sk_(?:live|test)_[A-Za-z0-9]{10,}|xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}"
               r"|AIza[0-9A-Za-z_-]{30,}|cfut_[A-Za-z0-9_-]{12,}|ya29\.[A-Za-z0-9_-]{20,})"),
    re.compile("(?i)" + WORD_START + r"(?:hooks\.slack\.com/services|discord(?:app)?\.com/api/webhooks)/\S+"),
    re.compile(WORD_START + r"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"),
]
# The (?!...) keeps the rule from taking the next line's label, such as "api_key_v2:", for a token.
BEARER_TOKEN_WITH_DIGIT = re.compile(r"(?i)(?P<label>(?:bearer|basic|token)(?:[ \t]+|\s+(?![\w-]{0,40}(?:key|secret|passw|token|credential)[\w-]{0,40}\\*[\"']?\s*(?::|=(?=[^=\s\"',}])))))(?=[A-Za-z0-9._~+/=-]*\d)[A-Za-z0-9._~+/=-]{8,}")
LABELLED_SECRETS = [
    re.compile(r"(?i)(?P<label>authorization:\s*(?:bearer|basic)\s+)[A-Za-z0-9._~+/=-]{8,}"),
    BEARER_TOKEN_WITH_DIGIT,
    re.compile(r"(?i)(?P<label>(?:set-)?cookie:\s*)[^\r\n]{8,}"),
    re.compile(r"(?i)(?P<label>(?:x-amz-signature|x-amz-security-token|x-goog-signature|[?&]sig(?:nature)?)=)[^&\s\"']{8,}"),
    # -u may sit lines below curl, after a body or a continued line.
    re.compile(r"(?i)(?P<label>" + WORD_START + r"curl\b[^|]{0,20000}?(?:\s|\\[nrt])-u\s+(?:\\*['\"])?[^\s:'\"]+:)[^\s'\"]{4,}"),
    re.compile(r"(?i)(?P<label>(?:(?<![a-z])|(?<=\\[bfnrt]))tokens?\w*\\*[\"']?\s*[=:]\s*\\*[\"']?)(?!\d+(?:[\s,}\"'\\]|$))[^\s\"'\\,}]{6,}"),
    re.compile(r"(?i)(?P<label>(?:password|passwd|passphrase|secret|api[_-]?key|access[_-]?key|private[_-]?key|credential|[a-z0-9]+_key)\w*"
               r"\\*[\"']?\s*[=:]\s*\\*[\"']?)[^\s\"'\\,}]{6,}"),
    re.compile(r"(?i)(?P<label>--(?:password|passwd|token|secret|api-key)[= ]\s*(?:\\*[\"'])?)[^\s\"']{6,}"),
    re.compile(r"(?P<label>://[^/\s:@]+:)[^@\s/]{3,}(?=@)"),
]


def redact(text):
    text = ANSI_COLOR.sub("", str(text))
    for pattern in SECRET_PATTERNS:
        text = pattern.sub("[REDACTED]", text)
    for pattern in LABELLED_SECRETS:
        text = pattern.sub(lambda m: m.group("label") + "[REDACTED]", text)
    return text
