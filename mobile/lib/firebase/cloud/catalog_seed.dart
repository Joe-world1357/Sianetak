/// The starting service catalog and Aswan service areas. An administrator writes them once from
/// the app ("Load the starting catalog"); existing rows are never overwritten.
library;

import 'ctx.dart' show Row;

Row _t(String ar, String en) => {'ar': ar, 'en': en};

Row _price(int? min, int? max) => min == null
    ? {'type': 'inspection_required', 'currency': 'EGP'}
    : {
        'type': 'indicative',
        'minMinor': min * 100,
        'maxMinor': max! * 100,
        'currency': 'EGP',
      };

const _areas = [
  ('aswan-city-centre', 'وسط مدينة أسوان', 'Aswan City Centre'),
  ('el-sahary', 'الصحاري', 'El Sahary'),
  ('kima', 'كيما', 'Kima'),
  ('el-seil', 'السيل', 'El Seil'),
  ('atlas', 'أطلس', 'Atlas'),
  ('west-aswan', 'غرب أسوان', 'West Aswan'),
];

typedef _Svc = (String, String, String, String, String, int?, int?);
typedef _Cat = (String, String, String, String, String, List<_Svc>);

const List<_Cat> _catalog = [
  (
    'plumbing',
    'سباكة',
    'Plumbing',
    'إصلاح التسريبات والحنفيات والسخانات وشبكات المياه.',
    'Leaks, taps, water heaters and water lines.',
    [
      (
        'plumbing-leak-repair',
        'إصلاح تسريب مياه',
        'Water leak repair',
        'كشف وإصلاح تسريبات المواسير والوصلات.',
        'Find and fix leaking pipes and joints.',
        150,
        400,
      ),
      (
        'plumbing-tap-replacement',
        'تركيب أو تغيير حنفية',
        'Tap installation or replacement',
        'تركيب حنفيات المطبخ والحمام أو استبدالها.',
        'Install or replace kitchen and bathroom taps.',
        100,
        250,
      ),
      (
        'plumbing-water-heater',
        'صيانة سخان مياه',
        'Water heater service',
        'فحص وصيانة سخانات المياه الكهربائية والغاز.',
        'Inspect and service electric and gas water heaters.',
        null,
        null,
      ),
    ],
  ),
  (
    'electrical',
    'كهرباء',
    'Electrical',
    'الأعطال الكهربائية والإنارة والمفاتيح والبرايز.',
    'Electrical faults, lighting, switches and sockets.',
    [
      (
        'electrical-fault-diagnosis',
        'كشف عطل كهربائي',
        'Electrical fault diagnosis',
        'تحديد سبب انقطاع الكهرباء أو فصل القاطع وإصلاحه.',
        'Find and fix the cause of power cuts or tripping breakers.',
        null,
        null,
      ),
      (
        'electrical-lighting-install',
        'تركيب إنارة',
        'Lighting installation',
        'تركيب النجف والكشافات ووحدات الإضاءة.',
        'Install ceiling lights, spotlights and fixtures.',
        120,
        350,
      ),
    ],
  ),
  (
    'air-conditioning',
    'تكييف',
    'Air conditioning',
    'صيانة وتنظيف وشحن أجهزة التكييف.',
    'AC servicing, cleaning and refrigerant recharge.',
    [
      (
        'ac-cleaning',
        'تنظيف وصيانة تكييف',
        'AC cleaning and service',
        'تنظيف الفلاتر والوحدات الداخلية والخارجية وفحص الأداء.',
        'Clean filters and indoor/outdoor units and check performance.',
        250,
        450,
      ),
      (
        'ac-not-cooling',
        'تكييف لا يبرّد',
        'AC not cooling',
        'فحص أسباب ضعف التبريد وإصلاحها.',
        'Diagnose and fix weak or no cooling.',
        null,
        null,
      ),
    ],
  ),
  (
    'carpentry',
    'نجارة',
    'Carpentry',
    'إصلاح الأبواب والأثاث والأقفال والدواليب.',
    'Doors, furniture, locks and cabinets.',
    [
      (
        'carpentry-door-repair',
        'إصلاح باب',
        'Door repair',
        'ضبط الأبواب وتغيير المفصلات والأكر.',
        'Adjust doors and replace hinges and handles.',
        150,
        500,
      ),
    ],
  ),
  (
    'painting',
    'نقاشة ودهانات',
    'Painting',
    'دهان الحوائط والأسقف والمعالجة البسيطة للشروخ.',
    'Wall and ceiling painting and minor crack repair.',
    [
      (
        'painting-room',
        'دهان غرفة',
        'Room painting',
        'تجهيز ودهان حوائط وسقف غرفة.',
        'Prepare and paint the walls and ceiling of a room.',
        null,
        null,
      ),
    ],
  ),
  (
    'appliances',
    'أجهزة منزلية',
    'Home appliances',
    'صيانة الغسالات والثلاجات والأجهزة المنزلية.',
    'Washing machines, fridges and other appliances.',
    [
      (
        'appliance-washing-machine',
        'صيانة غسالة',
        'Washing machine repair',
        'فحص وإصلاح أعطال الغسالات الأوتوماتيك والعادية.',
        'Diagnose and repair automatic and twin-tub washers.',
        200,
        600,
      ),
      (
        'appliance-refrigerator',
        'صيانة ثلاجة',
        'Refrigerator repair',
        'فحص ضعف التبريد والتسريب والأصوات المزعجة.',
        'Weak cooling, leaks and noisy operation.',
        null,
        null,
      ),
    ],
  ),
];

/// Documents to create, keyed by collection (each row carries its `id`).
({List<Row> categories, List<Row> services, List<Row> areas}) catalogSeed() {
  final categories = <Row>[];
  final services = <Row>[];
  for (var i = 0; i < _catalog.length; i++) {
    final c = _catalog[i];
    categories.add({
      'id': 'cat-${c.$1}',
      'slug': c.$1,
      'name': _t(c.$2, c.$3),
      'description': _t(c.$4, c.$5),
      'iconKey': c.$1 == 'air-conditioning' ? 'air_conditioning' : c.$1,
      'sortOrder': i,
      'active': true,
    });
    for (final s in c.$6) {
      services.add({
        'id': 'svc-${s.$1}',
        'slug': s.$1,
        'categoryId': 'cat-${c.$1}',
        'name': _t(s.$2, s.$3),
        'description': _t(s.$4, s.$5),
        'pricing': _price(s.$6, s.$7),
        'active': true,
      });
    }
  }
  final areas = [
    for (final a in _areas)
      {
        'id': 'area-${a.$1}',
        'slug': a.$1,
        'name': _t(a.$2, a.$3),
        'active': true,
      },
  ];
  return (categories: categories, services: services, areas: areas);
}
