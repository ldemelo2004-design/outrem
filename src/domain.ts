export type Filters={minAge:number;maxAge:number;gender:string;language:string};
export const defaults:Filters={minAge:18,maxAge:90,gender:'',language:''};
export function validFilters(f:Filters){return Number.isInteger(f.minAge)&&Number.isInteger(f.maxAge)&&f.minAge>=18&&f.maxAge<=90&&f.minAge<=f.maxAge&&['','woman','man','other'].includes(f.gender)&&f.language.length<=40;}
export function acceptRevision<T extends {revision:number}>(current:T,incoming:T):T{return incoming.revision>=current.revision?incoming:current;}
export function secondsRemaining(end:string,now=Date.now()){return Math.max(0,Math.ceil((Date.parse(end)-now)/1000));}