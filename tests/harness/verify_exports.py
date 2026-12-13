import json,glob,csv,re
from openpyxl import load_workbook
from pypdf import PdfReader
MONEY=['taxable','cgst','sgst','igst','total','cost','value','sale_rate','billed','returns','settled','outstanding','amount','revenue','profit']
RK={'sales':'Sales (net of credit notes)','purchases':'Purchases (net of debit notes)','gst':'GST / IGST summary','pnl':'Profit and loss','stock':'Inventory valuation','lowstock':'Low stock','cust_out':'Customer outstanding','sup_pay':'Supplier payable','collections':'Payment collections','products':'Product-wise sales and profit'}
out=[]
def rec(i,n,ok,d=''):out.append({'id':i,'name':n,'status':'PASS' if ok else 'FAIL','detail':d})
def same(a,b):
    if a in (None,'') and b in (None,''):return True
    try:return abs(float(a)-float(b))<0.005
    except:return str(a)==str(b)
for f in sorted(glob.glob('/tmp/dl/exp_*.json')):
    m=json.load(open(f));k=m['kind'];rows=m['rows'];cols=list(rows[0].keys()) if rows else []
    if not rows:continue
    notot=k in('pnl','gst');tot=[None if notot or c not in MONEY or c=='sale_rate' or (c=='cost' and k in('stock','lowstock')) else sum(float(r[c] or 0) for r in rows) for c in cols]
    try:
        d=list(csv.reader(open(f'/tmp/dl/{k}.csv',encoding='utf-8-sig',newline='')))
        ok=d[0]==cols and len(d)-1==len(rows) and all(same(d[i+1][j],rows[i][c]) for i in range(len(rows)) for j,c in enumerate(cols))
        rec(f'XV-{k}-csv',f'CSV content for "{k}": header, {len(rows)} rows and every value equal DB rows',ok,'' if ok else str(d[:2]))
    except Exception as e:rec(f'XV-{k}-csv',f'CSV content for "{k}"',False,str(e))
    try:
        ws=load_workbook(f'/tmp/dl/{k}.xlsx')['Report'];d=list(ws.iter_rows(values_only=True))
        ok=list(d[0])==cols and len(d)-1==len(rows) and all(same(d[i+1][j],rows[i][c]) for i in range(len(rows)) for j,c in enumerate(cols))
        rec(f'XV-{k}-xlsx',f'Excel content for "{k}": sheet "Report", header, {len(rows)} rows, every value equal DB rows',ok,'' if ok else str(d[:2]))
    except Exception as e:rec(f'XV-{k}-xlsx',f'Excel content for "{k}"',False,str(e))
    try:
        txt=''.join(p.extract_text() for p in PdfReader(f'/tmp/dl/{k}.pdf').pages);n=re.sub(r'\s+','',txt)
        miss=[]
        for need in (m['b'],RK[k],'Period:'+m['range'][0]+'to'+m['range'][1],'MADEBYTAQVION'):
            if re.sub(r'\s+','',need) not in n:miss.append(need)
        for r in (rows[0],rows[-1]):
            for c in cols:
                v=r[c];s=('%.2f'%float(v)) if (c in MONEY and v is not None) else ('' if v is None else str(v))
                if s and re.sub(r'\s+','',s) not in n:miss.append(f'{c}={s}')
        for c,x in zip(cols,tot):
            if x is not None and ('%.2f'%x) not in n:miss.append(f'total {c}={x:.2f}')
        rec(f'XV-{k}-pdf',f'PDF content for "{k}": title, business, period, footer, first/last row, totals',not miss,', '.join(miss))
    except Exception as e:rec(f'XV-{k}-pdf',f'PDF content for "{k}"',False,str(e))
json.dump(out,open('/tmp/results_V.json','w'))
print(len([x for x in out if x['status']=='PASS']),'pass',len([x for x in out if x['status']=='FAIL']),'fail')
for x in out:
    if x['status']=='FAIL':print(x['id'],x['detail'][:200])
