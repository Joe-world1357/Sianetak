import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sianetak_customer/features/admin/data/admin_repository.dart';
import 'package:sianetak_customer/features/auth/domain/auth_models.dart';
import 'package:sianetak_customer/features/catalog/domain/catalog_models.dart';
import 'package:sianetak_customer/features/jobs/domain/job_models.dart';
import 'package:sianetak_customer/features/notifications/data/notifications_repository.dart';
import 'package:sianetak_customer/features/requests/domain/request_models.dart';
import 'package:sianetak_customer/features/technician/domain/technician_models.dart';

/// Parses real `public.api` responses (recorded from the Supabase migrations by
/// supabase/tests/record_fixtures.py)
/// with the app's own models, so a change on either side that breaks the contract fails here.
dynamic fixture(String name) =>
    jsonDecode(File('test/fixtures/api/$name.json').readAsStringSync());

Map<String, dynamic> m(String name) => fixture(name) as Map<String, dynamic>;
List<Map<String, dynamic>> l(String name) =>
    (fixture(name) as List<dynamic>).cast<Map<String, dynamic>>();

void main() {
  test('catalog', () {
    final cats = l('categories').map(ServiceCategory.fromJson).toList();
    expect(cats, hasLength(6));
    expect(CategoryDetail.fromJson(m('category')).services, isNotEmpty);
    expect(
      ServiceDetail.fromJson(m('service')).summary.slug,
      'plumbing-leak-repair',
    );
    expect(RequestOptions.fromJson(m('request_options')).areas, hasLength(6));
    expect(l('areas').map(ServiceArea.fromJson), hasLength(6));
  });

  test(
    'a customer sees a pending request with its location and no technician',
    () {
      final d = RequestDetail.fromJson(m('request_detail_customer'));
      expect(d.summary.status, RequestStatus.submitted);
      expect(d.summary.reference, startsWith('SN-'));
      expect(d.technician, isNull);
      expect(
        RequestSummary.fromJson(
          (m('request_page')['items'] as List).first as Map<String, dynamic>,
        ).status,
        RequestStatus.submitted,
      );
      expect(l('addresses').map(SavedAddress.fromJson), isNotEmpty);
    },
  );

  test('an offered technician sees the area but not the address', () {
    final offered = OfferedJob.fromJson(l('offers').first);
    expect(offered.offer.status, OfferStatus.pending);
    final d = RequestDetail.fromJson(m('request_detail_offered_technician'));
    expect(d.offer, isNotNull);
    expect(d.addressDetails, isEmpty);
  });

  test('assigned, quoted, completed, rated and problem states parse', () {
    final assigned = RequestDetail.fromJson(
      m('request_detail_assigned_technician'),
    );
    expect(assigned.summary.status, RequestStatus.assigned);
    expect(assigned.technician, isNotNull);
    expect(assigned.addressDetails, isNotEmpty);
    expect(
      (m('jobs')['items'] as List).cast<Map<String, dynamic>>().map(
        RequestSummary.fromJson,
      ),
      hasLength(1),
    );
    final quoted = RequestDetail.fromJson(m('request_detail_quoted'));
    expect(quoted.summary.status, RequestStatus.quoted);
    expect(quoted.quote!.amountMinor, 25000);
    final done = RequestDetail.fromJson(m('request_detail_completed'));
    expect(done.summary.status, RequestStatus.completed);
    expect(done.payment!.commissionMinor, 2500);
    expect(RequestDetail.fromJson(m('request_detail_rated')).rating!.stars, 5);
    expect(
      RequestDetail.fromJson(m('request_detail_problem')).problem!.resolved,
      isFalse,
    );
  });

  test('chat, notifications, earnings, account', () {
    expect(
      l('messages').map(ChatMessage.fromJson).single.text,
      contains('call'),
    );
    expect(l('notifications').map(AppNotification.fromJson), isNotEmpty);
    expect(Earnings.fromJson(m('earnings')).netMinor, 22500);
    final me = AppUser.fromJson(m('me_customer'));
    expect(me.role, UserRole.customer);
    expect(me.roles, [UserRole.customer, UserRole.technician]);
    expect(me.email, isNotEmpty);
  });

  test('technician application and admin review', () {
    final own = OwnApplicationState.fromJson(m('own_application'));
    expect(own.application!.status, VerificationStatus.pendingReview);
    expect(
      l('applications_pending').map(ApplicationSummary.fromJson),
      hasLength(1),
    );
    final review = ReviewApplication.fromJson(m('application_review'));
    expect(review.application.fullName, 'New Tech');
    final overview = AdminOverview.fromJson(m('admin_overview'));
    expect(overview.pendingApplications, 1);
    expect(overview.commissionMinor, 2500);
    expect(l('admin_requests').map(RequestSummary.fromJson), isNotEmpty);
    expect(l('assignable').map(PersonRef.fromJson), isA<Iterable<PersonRef>>());
  });
}
