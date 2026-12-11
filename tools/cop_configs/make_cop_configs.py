"""Build the POG cop car configs (mod/vehicles/<model>/pog_*.pc) from the game's stock configs.

Usage: python3 tools/cop_configs/make_cop_configs.py <extracted game vehicles dir> <mod/vehicles>
The game dir holds bastion/, etk800/ and etkc/ with the stock .pc files (copied out of
content/vehicles/<model>.zip). Each POG config is a stock performance config with the stock police
equipment laid over it (Greyson's picks 2026-12-10). The info_pog_*.json files are written by hand.
"""
import sys,json,os
sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)));import jbeam_lenient as jbeam
V=sys.argv[1]
def pc(m,c): return jbeam.parse(open(f'{V}/{m}/{c}.pc',encoding='utf-8-sig').read())
BASTION_POLICE=['paint_design','bastion_roof_accessory','bastion_console','bastion_dash_accessory','bastion_police_laptop',
 'bastion_rollcage','bastion_partition','bastion_spotlight_L','bastion_spotlight_R','bastion_bumper_accessory_F',
 'bastion_trunk_accessory','soundscape_siren','bastion_lettering_trunk']
def overlay(base,donor,keys):
    out=json.loads(json.dumps(donor))
    for k in keys:
        if k in base['parts']: out['parts'][k]=base['parts'][k]
    return out
pol=pc('bastion','police_v8_awd_A')
res={}
sg=overlay(pol,pc('bastion','sport_gt_A'),BASTION_POLICE)
sg['parts']['bastion_ecu_speedlimit']='bastion_ecu_speedlimit_off'  # stock Sport GT is limited to 139 mph
res[('bastion','pog_sportgt')]=sg
bh=overlay(pol,pc('bastion','battlehawk_A'),BASTION_POLICE)
res[('bastion','pog_battlehawk')]=bh
etk=pc('etk800','844_police_A')
etk['parts']['etk_engine_i4_2.0_ecu']='etk_engine_i4_2.0_ecu_250_stage1'
etk['parts']['etk_engine_i4_2.0_internals']='etk_engine_i4_2.0_internals_heavy'
etk['parts']['lightbar_sign']=''
res[('etk800','pog_patrol')]=etk
hw=pc('etkc','kc6x_340_police_highway_A')
kc=json.loads(json.dumps(pc('etkc','kc8x_ttsport_plus_DCT')))
for k in ['etkc_lightbar','soundscape_siren','etkc_flashers']:
    kc['parts'][k]=hw['parts'][k]
for k,v in hw['parts'].items():
    if k.startswith('lightbar_'): kc['parts'][k]=v
kc['parts']['paint_design']=''
kc['parts']['soundscape_siren']='soundscape_siren_20'  # same siren as the other cops (Greyson 2026-12-11)
res[('etkc','pog_kc8x')]=kc
res[('bastion','pog_battlehawk')]['parts'].pop('bastion_bumper_accessory_F',None)  # no pushbar slot
outdir=sys.argv[2]
for (m,c),d in res.items():
    os.makedirs(f'{outdir}/{m}',exist_ok=True)
    open(f'{outdir}/{m}/{c}.pc','w').write(json.dumps(d,indent=2,sort_keys=False)+'\n')
print('ok')
