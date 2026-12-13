-- The starting service catalog and Aswan service areas (same content the local app shipped).
-- Idempotent: never overwrites an entry an administrator has edited.

create or replace function private.seed_catalog()
returns int
language plpgsql
set search_path = ''
as $$
declare
  v_a int;
  v_c int;
  v_s int;
begin
  insert into public.areas (id, slug, name, sort_order) values
    ('area-aswan-city-centre', 'aswan-city-centre', '{"ar": "وسط مدينة أسوان", "en": "Aswan City Centre"}'::jsonb, 0),
    ('area-el-sahary', 'el-sahary', '{"ar": "الصحاري", "en": "El Sahary"}'::jsonb, 1),
    ('area-kima', 'kima', '{"ar": "كيما", "en": "Kima"}'::jsonb, 2),
    ('area-el-seil', 'el-seil', '{"ar": "السيل", "en": "El Seil"}'::jsonb, 3),
    ('area-atlas', 'atlas', '{"ar": "أطلس", "en": "Atlas"}'::jsonb, 4),
    ('area-west-aswan', 'west-aswan', '{"ar": "غرب أسوان", "en": "West Aswan"}'::jsonb, 5)
  on conflict do nothing;
  get diagnostics v_a = row_count;
  insert into public.categories (id, slug, name, description, icon_key, sort_order) values
    ('cat-plumbing', 'plumbing', '{"ar": "سباكة", "en": "Plumbing"}'::jsonb, '{"ar": "إصلاح التسريبات والحنفيات والسخانات وشبكات المياه.", "en": "Leaks, taps, water heaters and water lines."}'::jsonb, 'plumbing', 0),
    ('cat-electrical', 'electrical', '{"ar": "كهرباء", "en": "Electrical"}'::jsonb, '{"ar": "الأعطال الكهربائية والإنارة والمفاتيح والبرايز.", "en": "Electrical faults, lighting, switches and sockets."}'::jsonb, 'electrical', 1),
    ('cat-air-conditioning', 'air-conditioning', '{"ar": "تكييف", "en": "Air conditioning"}'::jsonb, '{"ar": "صيانة وتنظيف وشحن أجهزة التكييف.", "en": "AC servicing, cleaning and refrigerant recharge."}'::jsonb, 'air_conditioning', 2),
    ('cat-carpentry', 'carpentry', '{"ar": "نجارة", "en": "Carpentry"}'::jsonb, '{"ar": "إصلاح الأبواب والأثاث والأقفال والدواليب.", "en": "Doors, furniture, locks and cabinets."}'::jsonb, 'carpentry', 3),
    ('cat-painting', 'painting', '{"ar": "نقاشة ودهانات", "en": "Painting"}'::jsonb, '{"ar": "دهان الحوائط والأسقف والمعالجة البسيطة للشروخ.", "en": "Wall and ceiling painting and minor crack repair."}'::jsonb, 'painting', 4),
    ('cat-appliances', 'appliances', '{"ar": "أجهزة منزلية", "en": "Home appliances"}'::jsonb, '{"ar": "صيانة الغسالات والثلاجات والأجهزة المنزلية.", "en": "Washing machines, fridges and other appliances."}'::jsonb, 'appliances', 5)
  on conflict do nothing;
  get diagnostics v_c = row_count;
  insert into public.services (id, slug, category_id, name, description, pricing) values
    ('svc-plumbing-leak-repair', 'plumbing-leak-repair', 'cat-plumbing', '{"ar": "إصلاح تسريب مياه", "en": "Water leak repair"}'::jsonb, '{"ar": "كشف وإصلاح تسريبات المواسير والوصلات.", "en": "Find and fix leaking pipes and joints."}'::jsonb, '{"type": "indicative", "minMinor": 15000, "maxMinor": 40000, "currency": "EGP"}'::jsonb),
    ('svc-plumbing-tap-replacement', 'plumbing-tap-replacement', 'cat-plumbing', '{"ar": "تركيب أو تغيير حنفية", "en": "Tap installation or replacement"}'::jsonb, '{"ar": "تركيب حنفيات المطبخ والحمام أو استبدالها.", "en": "Install or replace kitchen and bathroom taps."}'::jsonb, '{"type": "indicative", "minMinor": 10000, "maxMinor": 25000, "currency": "EGP"}'::jsonb),
    ('svc-plumbing-water-heater', 'plumbing-water-heater', 'cat-plumbing', '{"ar": "صيانة سخان مياه", "en": "Water heater service"}'::jsonb, '{"ar": "فحص وصيانة سخانات المياه الكهربائية والغاز.", "en": "Inspect and service electric and gas water heaters."}'::jsonb, '{"type": "inspection_required", "currency": "EGP"}'::jsonb),
    ('svc-electrical-fault-diagnosis', 'electrical-fault-diagnosis', 'cat-electrical', '{"ar": "كشف عطل كهربائي", "en": "Electrical fault diagnosis"}'::jsonb, '{"ar": "تحديد سبب انقطاع الكهرباء أو فصل القاطع وإصلاحه.", "en": "Find and fix the cause of power cuts or tripping breakers."}'::jsonb, '{"type": "inspection_required", "currency": "EGP"}'::jsonb),
    ('svc-electrical-lighting-install', 'electrical-lighting-install', 'cat-electrical', '{"ar": "تركيب إنارة", "en": "Lighting installation"}'::jsonb, '{"ar": "تركيب النجف والكشافات ووحدات الإضاءة.", "en": "Install ceiling lights, spotlights and fixtures."}'::jsonb, '{"type": "indicative", "minMinor": 12000, "maxMinor": 35000, "currency": "EGP"}'::jsonb),
    ('svc-ac-cleaning', 'ac-cleaning', 'cat-air-conditioning', '{"ar": "تنظيف وصيانة تكييف", "en": "AC cleaning and service"}'::jsonb, '{"ar": "تنظيف الفلاتر والوحدات الداخلية والخارجية وفحص الأداء.", "en": "Clean filters and indoor/outdoor units and check performance."}'::jsonb, '{"type": "indicative", "minMinor": 25000, "maxMinor": 45000, "currency": "EGP"}'::jsonb),
    ('svc-ac-not-cooling', 'ac-not-cooling', 'cat-air-conditioning', '{"ar": "تكييف لا يبرّد", "en": "AC not cooling"}'::jsonb, '{"ar": "فحص أسباب ضعف التبريد وإصلاحها.", "en": "Diagnose and fix weak or no cooling."}'::jsonb, '{"type": "inspection_required", "currency": "EGP"}'::jsonb),
    ('svc-carpentry-door-repair', 'carpentry-door-repair', 'cat-carpentry', '{"ar": "إصلاح باب", "en": "Door repair"}'::jsonb, '{"ar": "ضبط الأبواب وتغيير المفصلات والأكر.", "en": "Adjust doors and replace hinges and handles."}'::jsonb, '{"type": "indicative", "minMinor": 15000, "maxMinor": 50000, "currency": "EGP"}'::jsonb),
    ('svc-painting-room', 'painting-room', 'cat-painting', '{"ar": "دهان غرفة", "en": "Room painting"}'::jsonb, '{"ar": "تجهيز ودهان حوائط وسقف غرفة.", "en": "Prepare and paint the walls and ceiling of a room."}'::jsonb, '{"type": "inspection_required", "currency": "EGP"}'::jsonb),
    ('svc-appliance-washing-machine', 'appliance-washing-machine', 'cat-appliances', '{"ar": "صيانة غسالة", "en": "Washing machine repair"}'::jsonb, '{"ar": "فحص وإصلاح أعطال الغسالات الأوتوماتيك والعادية.", "en": "Diagnose and repair automatic and twin-tub washers."}'::jsonb, '{"type": "indicative", "minMinor": 20000, "maxMinor": 60000, "currency": "EGP"}'::jsonb),
    ('svc-appliance-refrigerator', 'appliance-refrigerator', 'cat-appliances', '{"ar": "صيانة ثلاجة", "en": "Refrigerator repair"}'::jsonb, '{"ar": "فحص ضعف التبريد والتسريب والأصوات المزعجة.", "en": "Weak cooling, leaks and noisy operation."}'::jsonb, '{"type": "inspection_required", "currency": "EGP"}'::jsonb)
  on conflict do nothing;
  get diagnostics v_s = row_count;
  return v_a + v_c + v_s;
end;
$$;

create or replace function private.op_seed_catalog()
returns jsonb
language plpgsql
set search_path = ''
as $$
begin
  perform private.viewer(array['admin']);
  return jsonb_build_object('created', private.seed_catalog());
end;
$$;

revoke execute on function private.seed_catalog() from public, anon, authenticated;
revoke execute on function private.op_seed_catalog() from public, anon, authenticated;

select private.seed_catalog();
