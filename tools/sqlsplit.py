import re, sys

START = re.compile(r'^(CREATE|ALTER|INSERT|UPDATE|DELETE|DO|GRANT|REVOKE|SET|DROP|COMMENT|SELECT|BEGIN|END)\b', re.I)

def split_statements(text):
    lines = text.split('\n')
    stmts = []      # (start_idx, end_idx, text)
    i = 0
    n = len(lines)
    while i < n:
        line = lines[i]
        if not START.match(line.strip()) or not line.strip():
            i += 1
            continue
        start = i
        depth = 0
        in_dollar = False
        dollar_tag = None
        while i < n:
            l = lines[i]
            # track dollar quoting
            for m in re.finditer(r'\$([A-Za-z_]*)\$', l):
                tag = m.group(1)
                if not in_dollar:
                    in_dollar = True; dollar_tag = tag
                elif tag == dollar_tag:
                    in_dollar = False; dollar_tag = None
            if not in_dollar:
                depth += l.count('(') - l.count(')')
                if l.rstrip().endswith(';') and depth <= 0:
                    i += 1
                    break
            i += 1
        stmts.append((start, i, '\n'.join(lines[start:i])))
    return lines, stmts

if __name__ == '__main__':
    text = open(sys.argv[1], encoding='utf-8').read()
    lines, stmts = split_statements(text)
    for s, e, t in stmts:
        head = t.strip().split('\n')[0][:90]
        print(f'{s+1:5d}-{e:5d}  {head}')
