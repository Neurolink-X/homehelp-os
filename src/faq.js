// One source of truth for the public FAQ and its server-built HTML.
export const faqs=[
 ['What can I book?','Explore everyday cleaning, laundry, kitchen preparation and other household tasks. See the <a href="/services/">service list</a> for details.'],
 ['Can I combine tasks?','Yes. Choose hourly help and add eligible chores to one timed visit. Specialised tasks may require a separate booking.'],
 ['How fast can someone arrive?','Instant requests depend on local coverage and professional availability. HomeHelp can accept your order while arranging a professional. Your visit is confirmed when a professional agrees to the assignment, including confirmation arranged by HomeHelp staff.'],
 ['Can I request repeat visits?','Daily and weekly repeat visits are generated after the first completed visit, subject to active coverage and pricing. Manage your plan in <a href="/account/">My bookings</a>.'],
 ['When will I see the price?','Check your PIN and select a service and duration to see available local rates. A city estimate is not a confirmed booking price.'],
 ['Can I cancel or reschedule a visit?','Open <a href="/account/">My bookings</a> to change a requested or assigned visit before it starts. Contact support if the action is no longer available.'],
 ['How are professionals approved?','Identity, a short safety check and practical service skills must be reviewed before a professional is approved to accept visits.'],
 ['What if my area is not available yet?','<a href="/locality/">Request coverage</a> or <a href="/support/?assist=1">ask our team for assistance</a>. An inquiry does not guarantee a visit.'],
 ['How do I get help?','<a href="/support/">Contact support</a>, <a href="/support/?callback=1">request a callback</a> or email <a href="mailto:neurolinkx1@gmail.com">neurolinkx1@gmail.com</a>. If a visit did not meet your expectations, report it to our team for review.']
];
export const faqHTML=()=>faqs.map(([q,a])=>'<details><summary>'+q+'</summary><p>'+a+'</p></details>').join('');
