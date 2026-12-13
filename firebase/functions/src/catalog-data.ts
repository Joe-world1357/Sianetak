/** Initial service catalog and Aswan service areas. Seeded once by the admin `seedCatalog` operation. */
type Text = { ar: string; en: string };
const t = (ar: string, en: string): Text => ({ ar, en });
const price = (min: number | null, max?: number) =>
  min === null
    ? { type: 'inspection_required', currency: 'EGP' }
    : { type: 'indicative', minMinor: min * 100, maxMinor: max! * 100, currency: 'EGP' };

export const AREAS: Array<[string, string, string]> = [
  ['aswan-city-centre', 'وسط مدينة أسوان', 'Aswan City Centre'],
  ['el-sahary', 'الصحاري', 'El Sahary'],
  ['kima', 'كيما', 'Kima'],
  ['el-seil', 'السيل', 'El Seil'],
  ['atlas', 'أطلس', 'Atlas'],
  ['west-aswan', 'غرب أسوان', 'West Aswan'],
];

type Svc = [string, string, string, string, string, number | null, number?];
type Cat = [string, string, string, string, string, Svc[]];
const CATALOG: Cat[] = [
  ['plumbing', 'سباكة', 'Plumbing', 'إصلاح التسريبات والحنفيات والسخانات وشبكات المياه.', 'Leaks, taps, water heaters and water lines.', [
    ['plumbing-leak-repair', 'إصلاح تسريب مياه', 'Water leak repair', 'كشف وإصلاح تسريبات المواسير والوصلات.', 'Find and fix leaking pipes and joints.', 150, 400],
    ['plumbing-tap-replacement', 'تركيب أو تغيير حنفية', 'Tap installation or replacement', 'تركيب حنفيات المطبخ والحمام أو استبدالها.', 'Install or replace kitchen and bathroom taps.', 100, 250],
    ['plumbing-water-heater', 'صيانة سخان مياه', 'Water heater service', 'فحص وصيانة سخانات المياه الكهربائية والغاز.', 'Inspect and service electric and gas water heaters.', null],
  ]],
  ['electrical', 'كهرباء', 'Electrical', 'الأعطال الكهربائية والإنارة والمفاتيح والبرايز.', 'Electrical faults, lighting, switches and sockets.', [
    ['electrical-fault-diagnosis', 'كشف عطل كهربائي', 'Electrical fault diagnosis', 'تحديد سبب انقطاع الكهرباء أو فصل القاطع وإصلاحه.', 'Find and fix the cause of power cuts or tripping breakers.', null],
    ['electrical-lighting-install', 'تركيب إنارة', 'Lighting installation', 'تركيب النجف والكشافات ووحدات الإضاءة.', 'Install ceiling lights, spotlights and fixtures.', 120, 350],
  ]],
  ['air-conditioning', 'تكييف', 'Air conditioning', 'صيانة وتنظيف وشحن أجهزة التكييف.', 'AC servicing, cleaning and refrigerant recharge.', [
    ['ac-cleaning', 'تنظيف وصيانة تكييف', 'AC cleaning and service', 'تنظيف الفلاتر والوحدات الداخلية والخارجية وفحص الأداء.', 'Clean filters and indoor/outdoor units and check performance.', 250, 450],
    ['ac-not-cooling', 'تكييف لا يبرّد', 'AC not cooling', 'فحص أسباب ضعف التبريد وإصلاحها.', 'Diagnose and fix weak or no cooling.', null],
  ]],
  ['carpentry', 'نجارة', 'Carpentry', 'إصلاح الأبواب والأثاث والأقفال والدواليب.', 'Doors, furniture, locks and cabinets.', [
    ['carpentry-door-repair', 'إصلاح باب', 'Door repair', 'ضبط الأبواب وتغيير المفصلات والأكر.', 'Adjust doors and replace hinges and handles.', 150, 500],
  ]],
  ['painting', 'نقاشة ودهانات', 'Painting', 'دهان الحوائط والأسقف والمعالجة البسيطة للشروخ.', 'Wall and ceiling painting and minor crack repair.', [
    ['painting-room', 'دهان غرفة', 'Room painting', 'تجهيز ودهان حوائط وسقف غرفة.', 'Prepare and paint the walls and ceiling of a room.', null],
  ]],
  ['appliances', 'أجهزة منزلية', 'Home appliances', 'صيانة الغسالات والثلاجات والأجهزة المنزلية.', 'Washing machines, fridges and other appliances.', [
    ['appliance-washing-machine', 'صيانة غسالة', 'Washing machine repair', 'فحص وإصلاح أعطال الغسالات الأوتوماتيك والعادية.', 'Diagnose and repair automatic and twin-tub washers.', 200, 600],
    ['appliance-refrigerator', 'صيانة ثلاجة', 'Refrigerator repair', 'فحص ضعف التبريد والتسريب والأصوات المزعجة.', 'Weak cooling, leaks and noisy operation.', null],
  ]],
];

export function buildCatalogDocs() {
  const categories: Array<Record<string, unknown>> = [];
  const services: Array<Record<string, unknown>> = [];
  CATALOG.forEach((c, i) => {
    categories.push({
      id: `cat-${c[0]}`, slug: c[0], name: t(c[1], c[2]), description: t(c[3], c[4]),
      iconKey: c[0] === 'air-conditioning' ? 'air_conditioning' : c[0], sortOrder: i, active: true,
    });
    for (const s of c[5]) {
      services.push({
        id: `svc-${s[0]}`, slug: s[0], categoryId: `cat-${c[0]}`, name: t(s[1], s[2]),
        description: t(s[3], s[4]), pricing: price(s[5], s[6]), active: true,
      });
    }
  });
  const areas = AREAS.map(([slug, ar, en]) => ({ id: `area-${slug}`, slug, name: t(ar, en), active: true }));
  return { categories, services, areas };
}
