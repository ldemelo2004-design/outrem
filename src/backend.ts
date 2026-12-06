import {createClient} from '@supabase/supabase-js';
// Public project endpoint and publishable key only. Never add service_role credentials here.
const url="https://xhvdaamovkxgqksahhdp.supabase.co";
const key="sb_publishable_6RFrPlu4nvgrl_40tskhmw_ncbq43Hg";
export const db=createClient(url,key,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true,storageKey:'outrem-auth-v1'}});
export const authRedirect='https://ldemelo2004-design.github.io/outrem/';
export function errorText(e:unknown){return e instanceof Error?e.message:typeof e==='object'&&e!==null&&'message' in e?String(e.message):'Não foi possível concluir a ação.';}
