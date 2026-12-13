import { getMessaging } from 'firebase-admin/messaging';
import { FieldValue, Firestore } from 'firebase-admin/firestore';
import { Push } from './ctx';

const TEXT: Record<string, { ar: string; en: string }> = {
  new_offer: { ar: 'طلب صيانة جديد متاح في منطقتك', en: 'A new maintenance request is available' },
  assigned: { ar: 'تم تعيين فني لطلبك', en: 'A technician was assigned to your request' },
  assigned_by_admin: { ar: 'تم تعيينك على طلب جديد', en: 'You were assigned a new job' },
  en_route: { ar: 'الفني في الطريق إليك', en: 'Your technician is on the way' },
  arrived: { ar: 'وصل الفني', en: 'Your technician has arrived' },
  quoted: { ar: 'وصلك عرض سعر من الفني', en: 'You received a quote' },
  quote_approved: { ar: 'تمت الموافقة على عرض السعر', en: 'Your quote was approved' },
  quote_rejected: { ar: 'تم رفض عرض السعر', en: 'Your quote was declined' },
  completed: { ar: 'تم إكمال طلبك', en: 'Your request is completed' },
  request_cancelled: { ar: 'تم إلغاء الطلب', en: 'The request was cancelled' },
  message: { ar: 'رسالة جديدة بخصوص الطلب', en: 'New message about the request' },
  rated: { ar: 'تلقيت تقييماً جديداً', en: 'You received a new rating' },
  problem_reported: { ar: 'تم الإبلاغ عن مشكلة في طلب', en: 'A problem was reported on a job' },
  problem_resolved: { ar: 'تم حل المشكلة المبلغ عنها', en: 'The reported problem was resolved' },
  request_unmatched: { ar: 'طلب بلا فني متاح', en: 'A request has no available technician' },
  application_submitted: { ar: 'طلب انضمام فني جديد', en: 'A new technician application' },
  application_approved: { ar: 'تم قبول حسابك كفني', en: 'Your technician account was approved' },
  application_rejected: { ar: 'تم رفض طلب الانضمام', en: 'Your technician application was rejected' },
  application_suspended: { ar: 'تم إيقاف حساب الفني', en: 'Your technician account was suspended' },
};

/**
 * Sends one FCM message per queued notice to every device token of the receiving account.
 * Tokens FCM reports as unregistered are removed. In-app notices are already stored in Firestore.
 */
export function makePushSender(db: Firestore) {
  return async (pushes: Push[]) => {
    for (const p of pushes) {
      const u = await db.doc(`users/${p.userId}`).get();
      const tokens = (u.data()?.fcmTokens ?? []) as string[];
      if (!tokens.length) continue;
      const lang = u.data()?.locale === 'en' ? 'en' : 'ar';
      const body = (TEXT[p.type] ?? { ar: 'تحديث جديد', en: 'New update' })[lang];
      const res = await getMessaging().sendEachForMulticast({
        tokens,
        notification: { title: lang === 'ar' ? 'صيانتك' : 'Sianetak', body: p.reference ? `${body} (${p.reference})` : body },
        data: { type: p.type, ...(p.requestId ? { requestId: p.requestId } : {}) },
        android: { priority: 'high' },
      });
      const dead = tokens.filter((_, i) => {
        const c = res.responses[i].error?.code;
        return c === 'messaging/registration-token-not-registered' || c === 'messaging/invalid-registration-token';
      });
      if (dead.length) await db.doc(`users/${p.userId}`).update({ fcmTokens: FieldValue.arrayRemove(...dead) });
    }
  };
}
