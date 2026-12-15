"""Build the LaTeX report from the Markdown report.

Usage (from this folder):
    python3 build.py "../Final report.md"
    xelatex final-report.tex   # run 3 times (table of contents, page x / N)

Needs pandoc, XeLaTeX (texlive-xetex, texlive-latex-extra) and the TeX Gyre
and DejaVu fonts. preamble.tex holds the style, front.tex the title page and
the contents page; the result final-report.tex is self-contained.
"""
import re, subprocess, sys
src = sys.argv[1]
md = open(src).read().split('\n')
PART_SUB = {'A':'Classical cryptography','B':'Post-quantum cryptography','C':'Literature'}
# drop the markdown title and intro paragraph (they live on the title/contents pages)
i = next(k for k,l in enumerate(md) if l.startswith('## Part A'))
md = md[i:]
out = []
inblock = False
for l in md:
    if l.startswith('```'):
        inblock = not inblock; out.append(l); continue
    if not inblock:
        m = re.match(r'^## Part ([ABC]): (.*)$', l)
        if m: out.append('\\reportpart{%s}{%s}\n' % (m.group(2), PART_SUB[m.group(1)])); continue
        m = re.match(r'^### \d+\. (.*)$', l)
        if m: out.append('# ' + m.group(1)); continue
        m = re.match(r'^#### \d+\.\d+ (.*)$', l)
        if m: out.append('## ' + m.group(1)); continue
        m = re.match(r'^#### (.*)$', l)
        if m: out.append('## ' + m.group(1) + ' {-}'); continue
    out.append(l)

def md_inline(t):
    # minimal markdown -> LaTeX for table cells (code and math protected by placeholders)
    keep = []
    def stash(m):
        x = m.group(0)
        keep.append(x if x.startswith('$') else '\\texttt{' + tex_esc(x[1:-1]) + '}')
        return '\x00%d\x00' % (len(keep) - 1)
    q = re.sub(r'\$[^$]+\$|`[^`]+`', stash, t)
    q = tex_esc(q)
    q = re.sub(r'(\d) (bytes|cycles|B)\b', r'\1~\2', q)
    q = re.sub(r'\*\*(.+?)\*\*', r'\\textbf{\1}', q)
    q = re.sub(r'(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])', r'\\emph{\1}', q)
    return re.sub('\x00(\\d+)\x00', lambda m: keep[int(m.group(1))], q)

def tex_esc(t):
    t = t.replace('\\', '\\textbackslash{}')
    for a, b in [('&', '\\&'), ('%', '\\%'), ('_', '\\_'), ('#', '\\#'), ('~', '\\textasciitilde{}')]:
        t = t.replace(a, b)
    return t

def plain_len(t):
    return len(re.sub(r'[*`$\\]', '', t))

def convert_table(rows):
    cells = [[c.strip() for c in r.strip().strip('|').split('|')] for r in rows]
    head, sep, body = cells[0], cells[1], cells[2:]
    n = len(head)
    aligns = ['c' if (s.startswith(':') and s.endswith(':')) else 'l' for s in sep]
    # desired width = longest cell; floor = longest unbreakable word (header words in bold count 1.1x)
    def tok(t, k=1.0):
        t = re.sub(r'(\d) (bytes|cycles|B)\b', r'\1~\2', re.sub(r'[*`$\\]', '', t))
        return max([k * len(x) for x in t.split()] + [1])
    want = [max([plain_len(r[i]) for r in body] + [0.6 * plain_len(head[i])]) for i in range(n)]
    floor = [max([tok(r[i]) for r in body] + [tok(head[i], 1.15)]) + 1 for i in range(n)]
    want = [max(a, b) for a, b in zip(want, floor)]
    cap_total = 92 - 2.2 * n          # characters across the line at \small
    lo, hi = 1.0, max(want)
    for _ in range(40):               # water-filling: cap long columns, never below their floor
        c = (lo + hi) / 2
        if sum(min(a, max(c, b)) for a, b in zip(want, floor)) > cap_total: hi = c
        else: lo = c
    w = [min(a, max(lo, b)) for a, b in zip(want, floor)]
    tot = sum(w)
    spec = []
    for i in range(n):
        h = n * w[i] / tot
        al = '\\centering' if aligns[i] == 'c' else '\\raggedright'
        spec.append('>{\\hsize=%.3f\\hsize%s\\arraybackslash}X' % (h, al))
    L = ['```{=latex}', '\\begin{center}\\small', '\\rowcolors{2}{white}{rowgray}',
         '\\begin{tabularx}{\\linewidth}{' + ' '.join(spec) + '}', '\\toprule',
         '\\rowcolor{navy!8}' + ' & '.join('\\textbf{%s}' % md_inline(c) for c in head) + ' \\\\', '\\midrule']
    for r in body:
        L.append(' & '.join(md_inline(c) for c in r) + ' \\\\')
    L += ['\\bottomrule', '\\end{tabularx}', '\\end{center}', '```']
    return L

def convert_tables(lines):
    out, buf, inb = [], [], False
    for l in lines:
        if l.startswith('```'):
            inb = not inb
        if not inb and l.startswith('|'):
            buf.append(l); continue
        if buf:
            out += convert_table(buf); buf = []
        out.append(l)
    if buf: out += convert_table(buf)
    return out

out = convert_tables(out)
open('body.md','w').write('\n'.join(out))
tex = subprocess.run(['pandoc','body.md','-f','markdown-auto_identifiers','-t','latex',
                      '--columns=100'],capture_output=True,text=True,check=True).stdout


KW = r'\b(function|for|in|if|return|repeat|times|finally|step)\b'
def esc(s):
    return s.replace('\\','\\textbackslash').replace('{','\\{').replace('}','\\}').replace('\\textbackslash','\\textbackslash{}')
def code_line(l):
    k = l.find('#')
    code, com = (l, '') if k < 0 else (l[:k], l[k:])
    code = esc(code)
    code = re.sub(KW, lambda m: '\\kw{%s}' % m.group(1), code)
    if com: com = '\\cmt{%s}' % esc(com)
    return code + com
def block_repl(m):
    lines = m.group(1).rstrip('\n').split('\n')
    body = '\n'.join(code_line(l) for l in lines)
    return ('\\begin{codebox}\n\\begin{Verbatim}[commandchars=\\\\\\{\\},fontsize=\\footnotesize,breaklines=true]\n'
            + body + '\n\\end{Verbatim}\n\\end{codebox}\n')
tex = re.sub(r'\\begin\{verbatim\}\n(.*?)\\end\{verbatim\}\n', block_repl, tex, flags=re.S)
tex = re.sub(r'\\addcontentsline\{toc\}\{subsection\}\{AI Tools Usage Statement\}\n','',tex)
k = tex.find('\\subsection{References}')
if k >= 0:
    ref = tex[k:]
    ref = ref.replace('\\begin{itemize}', '{\\raggedright\\begin{description}[leftmargin=5.6em,labelwidth=5.1em,labelsep=0.5em,align=left,itemsep=2pt,font=\\normalfont\\bfseries\\color{navy}]', 1)
    ref = ref.replace('\\end{itemize}', '\\end{description}\\par}', 1)
    ref = re.sub(r'\\item\s*\n?\s*\\textbf\{\{\[\}(.*?)\{\]\}\},?\s*\\textbf\{\{\[\}(.*?)\{\]\}\}', lambda m: '\\item[{[%s], [%s]}]' % (m.group(1), m.group(2)), ref)
    ref = re.sub(r'\\item\s*\n?\s*\\textbf\{\{\[\}(.*?)\{\]\}\}', lambda m: '\\item[{[%s]}]' % m.group(1), ref)
    ref = re.sub(r'(https://[^\s,]+?)(?=[\s,]|$)', lambda m: '\\url{%s}' % m.group(1).rstrip('.'), ref, flags=re.M)
    tex = tex[:k] + ref
open('body.tex','w').write(tex)
doc = open('preamble.tex').read() + open('front.tex').read() + '\n' + tex + '\n\\end{document}\n'
open('final-report.tex','w').write(doc)
