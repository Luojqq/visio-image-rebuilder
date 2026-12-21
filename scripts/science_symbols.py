"""Scientific symbol, LaTeX formula conversion and control-block helpers."""

import os
from pathlib import Path
import re
import subprocess
import tempfile

from PIL import Image

GREEK_TO_UNICODE = {
    'alpha': 'α', 'beta': 'β', 'gamma': 'γ', 'delta': 'δ', 'epsilon': 'ε',
    'varepsilon': 'ε', 'zeta': 'ζ', 'eta': 'η', 'theta': 'θ', 'vartheta': 'ϑ',
    'iota': 'ι', 'kappa': 'κ', 'lambda': 'λ', 'mu': 'μ', 'nu': 'ν', 'xi': 'ξ',
    'pi': 'π', 'varpi': 'ϖ', 'rho': 'ρ', 'varrho': 'ϱ', 'sigma': 'σ',
    'varsigma': 'ς', 'tau': 'τ', 'upsilon': 'υ', 'phi': 'φ', 'varphi': 'φ',
    'chi': 'χ', 'psi': 'ψ', 'omega': 'ω',
    'Gamma': 'Γ', 'Delta': 'Δ', 'Theta': 'Θ', 'Lambda': 'Λ', 'Xi': 'Ξ',
    'Pi': 'Π', 'Sigma': 'Σ', 'Upsilon': 'Υ', 'Phi': 'Φ', 'Psi': 'Ψ', 'Omega': 'Ω',
}

OPERATORS_TO_UNICODE = {
    'pm': '±', 'mp': '∓', 'times': '×', 'cdot': '·', 'div': '÷',
    'le': '≤', 'leq': '≤', 'ge': '≥', 'geq': '≥', 'ne': '≠', 'neq': '≠',
    'approx': '≈', 'equiv': '≡', 'sim': '∼', 'propto': '∝', 'infty': '∞',
    'partial': '∂', 'nabla': '∇', 'sum': '∑', 'prod': '∏',
    'int': '∫', 'iint': '∬', 'iiint': '∭', 'oint': '∮',
    'to': '→', 'rightarrow': '→', 'leftarrow': '←', 'leftrightarrow': '↔',
    'Rightarrow': '⇒', 'Leftarrow': '⇐', 'Leftrightarrow': '⇔',
    'forall': '∀', 'exists': '∃', 'in': '∈', 'notin': '∉',
    'subset': '⊂', 'subseteq': '⊆', 'cup': '∪', 'cap': '∩',
    'circ': '°', 'degree': '°', 'angle': '∠', 'perp': '⊥', 'parallel': '∥',
    'dots': '…', 'ldots': '…', 'cdots': '⋯',
}

ALL_COMMANDS = {**GREEK_TO_UNICODE, **OPERATORS_TO_UNICODE}

UNICODE_TO_LATEX_CMD = {
    'α': r'\alpha', 'β': r'\beta', 'γ': r'\gamma', 'δ': r'\delta', 'ε': r'\epsilon',
    'ζ': r'\zeta', 'η': r'\eta', 'θ': r'\theta', 'ϑ': r'\vartheta', 'ι': r'\iota',
    'κ': r'\kappa', 'λ': r'\lambda', 'μ': r'\mu', 'ν': r'\nu', 'ξ': r'\xi',
    'π': r'\pi', 'ρ': r'\rho', 'σ': r'\sigma', 'τ': r'\tau', 'υ': r'\upsilon',
    'φ': r'\phi', 'χ': r'\chi', 'ψ': r'\psi', 'ω': r'\omega',
    'Γ': r'\Gamma', 'Δ': r'\Delta', 'Θ': r'\Theta', 'Λ': r'\Lambda', 'Ξ': r'\Xi',
    'Π': r'\Pi', 'Σ': r'\Sigma', 'Υ': r'\Upsilon', 'Φ': r'\Phi', 'Ψ': r'\Psi',
    'Ω': r'\Omega', '±': r'\pm', '∓': r'\mp', '×': r'\times', '÷': r'\div',
    '≤': r'\leq', '≥': r'\geq', '≠': r'\neq', '≈': r'\approx', '≡': r'\equiv',
    '∝': r'\propto', '∞': r'\infty', '∂': r'\partial', '∇': r'\nabla',
    '∑': r'\sum', '∏': r'\prod', '∫': r'\int', '∬': r'\iint', '∮': r'\oint',
    '√': r'\sqrt', '→': r'\rightarrow', '←': r'\leftarrow', '↔': r'\leftrightarrow',
    '⇒': r'\Rightarrow', '⇐': r'\Leftarrow', '⇔': r'\Leftrightarrow',
    '∀': r'\forall', '∃': r'\exists', '∈': r'\in', '∉': r'\notin',
    '°': r'^{\circ}',
}

SUBSCRIPT_MAP = str.maketrans(
    '0123456789+-=()aeoxhklmnpstij',
    '₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₒₓₕₖₗₘₙₚₛₜᵢⱼ',
)
SUPERSCRIPT_MAP = str.maketrans(
    '0123456789+-=()ni',
    '⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ',
)
SUBSCRIPT_REV = {v: k for k, v in zip(
    '0123456789+-=()aeoxhklmnpstij',
    '₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₒₓₕₖₗₘₙₚₛₜᵢⱼ',
)}
SUPERSCRIPT_REV = {v: k for k, v in zip(
    '0123456789+-=()ni',
    '⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ',
)}

SCIENTIFIC_CHARS = set(UNICODE_TO_LATEX_CMD) | set(SUBSCRIPT_REV) | set(SUPERSCRIPT_REV) | {'−', '·'}


def _read_group(text, index):
    """Read a braced group `{...}` or single token starting at index."""
    while index < len(text) and text[index].isspace():
        index += 1
    if index >= len(text):
        return '', index
    if text[index] == '{':
        depth = 0
        start = index + 1
        i = index
        while i < len(text):
            if text[i] == '{':
                depth += 1
            elif text[i] == '}':
                depth -= 1
                if depth == 0:
                    return text[start:i], i + 1
            i += 1
        return text[start:], len(text)
    if text[index] == '\\':
        m = re.match(r'\\[A-Za-z]+|\\.', text[index:])
        if m:
            return m.group(0), index + len(m.group(0))
    return text[index], index + 1


def _to_script(content, table, marker):
    rendered = latex_to_unicode(content).strip()
    if not rendered:
        return ''
    valid = set(SUBSCRIPT_REV.values() if marker == '_' else SUPERSCRIPT_REV.values())
    allowed = set('0123456789+-=()aeoxhklmnpstij' if marker == '_' else '0123456789+-=()ni')
    if all(ch in allowed for ch in rendered):
        return rendered.translate(table)
    if all(ch in valid for ch in rendered):
        return rendered
    return f'{marker}{rendered}' if len(rendered) == 1 else f'{marker}({rendered})'


def _needs_parens(part):
    stripped = part.strip()
    if not stripped:
        return False
    if stripped.startswith('(') and stripped.endswith(')'):
        return False
    return bool(re.search(r'[+\-−\s]', stripped))


def latex_to_unicode(expr):
    """Convert common LaTeX math expressions to readable editable Unicode text."""
    if not expr:
        return ''
    text = expr.strip()
    if text.startswith('$$') and text.endswith('$$') and len(text) >= 4:
        text = text[2:-2].strip()
    elif text.startswith('$') and text.endswith('$') and len(text) >= 2:
        text = text[1:-1].strip()
    elif text.startswith(r'\[') and text.endswith(r'\]'):
        text = text[2:-2].strip()

    out = []
    i = 0
    while i < len(text):
        ch = text[i]
        if ch == '\\':
            m = re.match(r'\\([A-Za-z]+)', text[i:])
            if m:
                cmd = m.group(1)
                i += len(m.group(0))
                if cmd in ('left', 'right', 'big', 'Big', 'bigg', 'Bigg', 'displaystyle'):
                    continue
                if cmd in ('text', 'mathrm', 'mathbf', 'mathit', 'mathsf', 'operatorname', 'mathcal'):
                    inner, i = _read_group(text, i)
                    out.append(latex_to_unicode(inner) if cmd != 'text' else inner)
                    continue
                if cmd in ('frac', 'dfrac', 'tfrac'):
                    num, i = _read_group(text, i)
                    den, i = _read_group(text, i)
                    rn, rd = latex_to_unicode(num), latex_to_unicode(den)
                    if _needs_parens(rn):
                        rn = f'({rn})'
                    if _needs_parens(rd):
                        rd = f'({rd})'
                    out.append(f'{rn}/{rd}')
                    continue
                if cmd == 'sqrt':
                    if i < len(text) and text[i] == '[':
                        end = text.find(']', i)
                        if end != -1:
                            i = end + 1
                    inner, i = _read_group(text, i)
                    rendered = latex_to_unicode(inner)
                    out.append(f'√{rendered}' if len(rendered) <= 1 else f'√({rendered})')
                    continue
                if cmd in ALL_COMMANDS:
                    out.append(ALL_COMMANDS[cmd])
                    continue
                out.append(cmd)
                continue
            if i + 1 < len(text):
                nxt = text[i + 1]
                out.append(' ' if nxt in ',;:! ' else nxt)
                i += 2
                continue
        if ch in ('_', '^'):
            inner, i = _read_group(text, i + 1)
            out.append(_to_script(inner, SUBSCRIPT_MAP if ch == '_' else SUPERSCRIPT_MAP, ch))
            continue
        if ch in ('{', '}'):
            i += 1
            continue
        out.append(ch)
        i += 1
    result = ''.join(out)
    result = re.sub(r'[ \t]{2,}', ' ', result)
    return result.strip()


def unicode_to_latex(text):
    """Return canonical LaTeX when text contains scientific or math notation, else None."""
    if not text or not text.strip():
        return None
    raw = text.strip()
    has_math_symbol = any(ch in SCIENTIFIC_CHARS for ch in raw)
    has_transfer = bool(re.search(r'(?:^|\s)(?:1\s*/\s*s|d[a-zA-Z]\s*/\s*d[a-zA-Z]|[A-Za-z]_[A-Za-z0-9]+|[A-Za-z]\^[A-Za-z0-9]+)(?:\s|$)', raw))
    has_backslash = '\\' in raw and bool(re.search(r'\\[A-Za-z]+', raw))
    if not (has_math_symbol or has_transfer or has_backslash):
        return None
    if has_backslash:
        return raw

    out = []
    i = 0
    while i < len(raw):
        ch = raw[i]
        if ch in SUBSCRIPT_REV:
            buf = []
            while i < len(raw) and raw[i] in SUBSCRIPT_REV:
                buf.append(SUBSCRIPT_REV[raw[i]])
                i += 1
            out.append('_{' + ''.join(buf) + '}')
            continue
        if ch in SUPERSCRIPT_REV:
            buf = []
            while i < len(raw) and raw[i] in SUPERSCRIPT_REV:
                buf.append(SUPERSCRIPT_REV[raw[i]])
                i += 1
            out.append('^{' + ''.join(buf) + '}')
            continue
        if ch in UNICODE_TO_LATEX_CMD:
            cmd = UNICODE_TO_LATEX_CMD[ch]
            if out and out[-1][-1:].isalpha() and cmd.startswith('\\'):
                out.append(' ')
            out.append(cmd)
            if i + 1 < len(raw) and raw[i + 1].isalpha() and cmd.startswith('\\'):
                out.append(' ')
            i += 1
            continue
        out.append('-' if ch == '−' else ch)
        i += 1
    expr = ''.join(out)
    expr = re.sub(r'\b1\s*/\s*s\b', r'\\frac{1}{s}', expr)
    expr = re.sub(r'\bd([a-zA-Z])\s*/\s*dt\b', r'\\frac{d\1}{dt}', expr)
    return re.sub(r'\s{2,}', ' ', expr).strip()


def classify_control_role(node):
    """Identify standard scientific control-system block roles."""
    text = (node.get('text') or '').strip()
    latex = (node.get('latex') or '').strip()
    kind = node.get('type', '')
    compact = re.sub(r'\s+', '', text)
    if kind == 'ellipse' and (compact in {'Σ', '+', '-', '±', '×', '+-', '-+'} or latex in {r'\Sigma', r'\sum'}):
        return 'sum'
    if compact in {'1/s', '∫', '∫dt'} or r'\frac{1}{s}' in latex or latex.startswith(r'\int'):
        return 'integrator'
    if re.search(r'\bPID\b', text) or any(tok in text for tok in ('Kp', 'Ki', 'Kd', 'Kₚ', 'Kᵢ')):
        return 'pid'
    return None


def recognize_formula_image(image_array, formula_python=None, timeout=25):
    """Optionally recognize a cropped formula image via rapid-latex-ocr when enabled."""
    if not formula_python and os.environ.get('REBUILDER_FORMULA_OCR') != '1':
        return None
    if formula_python is None:
        candidate = Path(__file__).resolve().parents[1] / 'outputs/formula-env/Scripts/python.exe'
        if candidate.is_file():
            formula_python = candidate
    try:
        if formula_python is None:
            from rapid_latex_ocr import LaTeXOCR  # type: ignore
            engine = LaTeXOCR()
            with tempfile.TemporaryDirectory() as temp:
                png = Path(temp) / 'formula.png'
                Image.fromarray(image_array).save(png)
                latex, _ = engine(png.read_bytes())
                return str(latex).strip() or None
        with tempfile.TemporaryDirectory() as temp:
            png = Path(temp) / 'formula.png'
            Image.fromarray(image_array).save(png)
            code = (
                "import sys; from pathlib import Path; from rapid_latex_ocr import LaTeXOCR; "
                "res, _ = LaTeXOCR()(Path(sys.argv[1]).read_bytes()); print(res)"
            )
            proc = subprocess.run(
                [str(formula_python), '-c', code, str(png)],
                capture_output=True, text=True, timeout=timeout, check=True,
            )
            return proc.stdout.strip() or None
    except Exception:
        return None
