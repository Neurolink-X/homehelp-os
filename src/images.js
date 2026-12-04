// Individual original WebP assets are imported into assets/services/.
// Existing bundled artwork stays visible until its replacement loads.
export const servicePhoto=slug=>'/assets/services/'+encodeURIComponent(slug)+'.webp';
export function hydratePhotos(root=document){for(const img of root.querySelectorAll('img[data-photo]')){if(img.dataset.photoChecked)continue;img.dataset.photoChecked='1';const next=new Image();next.onload=()=>{img.src=next.src;img.classList.add('original-photo');};next.src=img.dataset.photo;}}
