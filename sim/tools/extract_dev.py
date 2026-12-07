# Turn device instances inside psf_top.v into top-level ports (so devices can live outside).
import re,sys
top=sys.argv[1]
s=open(top).read()

def module_ports(path, modname):
    t=open(path).read()
    m=re.search(r'module\s+'+modname+r'\b(.*?)\);',t,re.S)
    body=m.group(1)
    # drop parameter block
    body=re.sub(r'#\s*\(.*?\)\s*\(', '(', body, flags=re.S)
    ports={}
    for d,w,n in re.findall(r'(input|output)\s*(\[[^\]]*\])?\s*(\w+)',body):
        ports[n]=(d,w or '')
    return ports

def extract(modname, inst, prefix, path, extra_skip=(), keep=None):
    global s
    m=re.search(r'\n'+modname+r'\s*\n(#\s*\(.*?\)\s*\n)?'+inst+r'\s*\n\((.*?)\n\);\n', s, re.S)
    assert m, inst
    conns=re.findall(r'\.(\w+)\s*\(([^()]*)\)', m.group(2))
    ports=module_ports(path, modname)
    newports=[]; assigns=[]
    for p,w in conns:
        w=w.strip()
        if p in ('clk_i','rst_i') or p in extra_skip: continue
        d,width=ports[p]
        base=re.sub(r'_(i|o)$','',p)
        if keep is not None and p not in keep:
            if d=='output' and w:
                val = "1'b1" if (p.endswith('bready_o') or p.endswith('rready_o') or p=='tx_o') else "{%s{1'b0}}"%(width.strip('[]').split(':')[0].strip()+'+1' if width else '1')
                assigns.append('assign %s = %s;'%(w,val))
            continue
        base=re.sub(r'^cdrom_','',base) if prefix=='cdrom_' else base
        if d=='input':
            pn=prefix+base+'_o'; newports.append('    ,output %-8s %s'%(width,pn))
            assigns.append('assign %s = %s;'%(pn, w if w else "1'b0"))
        else:
            pn=prefix+base+'_i'; newports.append('    ,input  %-8s %s'%(width,pn))
            if w: assigns.append('assign %s = %s;'%(w,pn))
    s=s[:m.start()]+'\n// ['+inst+'] moved outside of psf_top (MiSTer port)\n'+'\n'.join(assigns)+'\n'+s[m.end():]
    return newports

base=sys.argv[2]
np=[]
np+=extract('spu','u_spu','spu_',base+'/spu/spu.v')
np+=extract('mdec','u_mdec','mdec_',base+'/mdec/mdec.v')
np+=extract('cdrom','u_cdrom','cdrom_',base+'/../cdrom_stub/cdrom.v',keep=('cfg_addr_i','cfg_data_wr_i','cfg_stb_i','cfg_cyc_i','cfg_sel_i','cfg_we_i','cdrom_p2m_accept_i','cdrom_p2m_dma_en_i','cdrom_p2m_dma_bs_i','cfg_data_rd_o','cfg_stall_o','cfg_ack_o','cfg_err_o','irq_o','cdrom_p2m_dreq_o','cdrom_p2m_valid_o','cdrom_p2m_data_o'))
open(top,'w').write(s)
open(top+'.newports','w').write('\n'.join(np)+'\n')
