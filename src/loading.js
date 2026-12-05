// Lightweight, inline loading placeholders. Never a full-screen splash or fake content.
const escapeLabel=value=>String(value).replace(/[&<>"']/g,x=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[x]));
const bar=(size='long')=>'<span class="sk-bar sk-'+size+'"></span>';
const row=()=>'<div class="sk-row"><span class="sk-thumb"></span><div>'+bar('medium')+bar('short')+'</div></div>';
const field=()=>'<div class="sk-field">'+bar('short')+'<span class="sk-input"></span></div>';
export function skeleton(kind='list',label='Loading details…'){
 const variants={form:()=>field()+field()+field()+'<span class="sk-button"></span>',list:()=>row()+row(),detail:()=>'<span class="sk-media"></span>'+bar('medium')+bar()+bar('short'),dashboard:()=>'<div class="sk-metrics">'+[1,2,3].map(()=>'<div>'+bar('short')+bar('medium')+'</div>').join('')+'</div>'+row()+row(),compact:()=>bar('medium')+bar('short')};
 const type=Object.hasOwn(variants,kind)?kind:'list';
 return '<div class="page-skeleton skeleton-'+type+'" data-skeleton="'+type+'"><p class="sk-status" role="status">'+escapeLabel(label)+'</p><div class="sk-shapes" aria-hidden="true">'+variants[type]()+'</div></div>';
}
