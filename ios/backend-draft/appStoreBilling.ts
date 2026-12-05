// DRAFT — not wired into index.ts and NOT deployed. Target location: backend/functions/src/appStoreBilling.ts
// See ios/backend-draft/README.md for the patch plan, setup steps and what needs the user's OK.
//
// App Store (StoreKit 2) billing for the iOS app, modelled on playBilling.ts:
//  - verifyAppStorePurchase (callable): the app sends the signed transaction (JWS) right after a
//    purchase, on restore and for every Transaction.updates entry; we verify Apple's signature chain,
//    check that the purchase belongs to the calling account (appAccountToken), map the productId to
//    the payment package whose `appStoreProductId` matches, and grant the membership + `levelId`.
//  - appStoreNotifications (HTTPS): App Store Server Notifications V2 — renewals, auto-renew off,
//    grace period, expiry, refunds, revocations.
//
// Dependency to add (functions/package.json):  "@apple/app-store-server-library": "^1.5.0"
// Apple root certificates (public, NOT secrets) in functions/certs/:
//   AppleRootCA-G3.cer, AppleIncRootCertificate.cer, AppleComputerRootCertificate.cer
//   from https://www.apple.com/certificateauthority/
// Parameter (set at deploy time, not a secret): APPSTORE_APP_APPLE_ID = numeric Apple ID of the app
//   (App Store Connect → App Information → Apple ID). Required to verify Production data.

import { createHash } from "crypto";
import { readFileSync } from "fs";
import { join } from "path";
import { logger } from "firebase-functions";
import { defineString } from "firebase-functions/params";
import { FieldValue, Timestamp } from "firebase-admin/firestore";
import { HttpsError, onCall, onRequest } from "firebase-functions/v2/https";
import {
  Environment,
  JWSRenewalInfoDecodedPayload,
  JWSTransactionDecodedPayload,
  NotificationTypeV2,
  SignedDataVerifier,
  Subtype,
  Type,
  VerificationException,
  VerificationStatus,
} from "@apple/app-store-server-library";
import { getDb } from "./shared/firebase";
import { requireUser } from "./shared/appCheck";
import { writeAuditLog } from "./adminAuditLog";
import { durationDays } from "./revolut/payments";
import { DELETED_USER_MARKER } from "./shared/userDataCleanup";
import { isCouponStoreOffer, settleStoreCouponReservation } from "./coupons";

const BUNDLE_ID = "com.fairco.trap";
const APP_APPLE_ID = defineString("APPSTORE_APP_APPLE_ID", { default: "" });
const PURCHASES = "appstore_purchases";       // doc id = originalTransactionId
const NOTIFICATIONS = "appstore_notifications"; // doc id = notificationUUID (dedupe)

// ─── Verification ─────────────────────────────────────────────────────────────

let roots: Buffer[] | null = null;
function appleRoots(): Buffer[] {
  if (!roots) {
    const dir = join(__dirname, "..", "certs");
    roots = ["AppleRootCA-G3.cer", "AppleIncRootCertificate.cer", "AppleComputerRootCertificate.cer"]
      .map((f) => readFileSync(join(dir, f)));
  }
  return roots;
}

const verifiers = new Map<Environment, SignedDataVerifier>();
function verifier(env: Environment): SignedDataVerifier {
  let v = verifiers.get(env);
  if (!v) {
    const appId = Number(APP_APPLE_ID.value()) || undefined;
    if (env === Environment.PRODUCTION && !appId) {
      throw new Error("APPSTORE_APP_APPLE_ID is not set");
    }
    v = new SignedDataVerifier(appleRoots(), true, env, BUNDLE_ID, appId);
    verifiers.set(env, v);
  }
  return v;
}

/** Production first; TestFlight / Xcode sandbox purchases fall back to the Sandbox verifier. */
async function verifyFor<T>(fn: (v: SignedDataVerifier) => Promise<T>): Promise<T> {
  try {
    return await fn(verifier(Environment.PRODUCTION));
  } catch (err) {
    if (err instanceof VerificationException && err.status === VerificationStatus.INVALID_ENVIRONMENT) {
      return await fn(verifier(Environment.SANDBOX));
    }
    throw err;
  }
}

/**
 * Same derivation as StoreService.appAccountToken (Swift): SHA-256("trapp:" + uid), first 16 bytes,
 * version nibble 5, RFC 4122 variant — a stable UUID per Firebase uid.
 */
export function appAccountTokenFor(uid: string): string {
  const b = createHash("sha256").update("trapp:" + uid).digest().subarray(0, 16);
  b[6] = (b[6] & 0x0f) | 0x50;
  b[8] = (b[8] & 0x3f) | 0x80;
  const h = b.toString("hex");
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

type Db = FirebaseFirestore.Firestore;

async function packageForProduct(db: Db, productId: string, packageId?: string) {
  if (packageId) {
    const snap = await db.collection("payment_packages").doc(packageId).get();
    if (snap.exists && String(snap.data()?.appStoreProductId ?? "").trim() === productId) return snap;
  }
  const q = await db.collection("payment_packages").where("appStoreProductId", "==", productId).limit(1).get();
  return q.empty ? null : q.docs[0];
}

function isSubscription(tx: JWSTransactionDecodedPayload): boolean {
  return tx.type === Type.AUTO_RENEWABLE_SUBSCRIPTION;
}

// ─── verifyAppStorePurchase ───────────────────────────────────────────────────
// Input: { signedTransaction, transactionId?, originalTransactionId?, productId?, packageId?,
//          reservationId?, offerId? }
// Output: { ok, active, membershipExpiresAt?, alreadyProcessed?, coupon? }
// Coupon (docs/KUPONOK-ES-HIRLEVEL-2026-12-05.md §3): with reservationId the reservation is settled
// against the transaction's own offerIdentifier (the app's offerId is only informational) —
// completed when the reserved promotional offer was bought, released otherwise. Idempotent.
// Idempotent: one appstore_purchases doc per originalTransactionId (a subscription's renewals share it).
// The app only calls Transaction.finish() after this returns without error.

export const verifyAppStorePurchase = onCall(async (request) => {
  const uid = requireUser(request);
  const data = (request.data ?? {}) as Record<string, unknown>;
  const jws = typeof data.signedTransaction === "string" ? data.signedTransaction.trim() : "";
  const packageIdHint = typeof data.packageId === "string" ? data.packageId.trim() : undefined;
  const reservationId = typeof data.reservationId === "string" ? data.reservationId.trim() : "";
  if (!jws) throw new HttpsError("invalid-argument", "signedTransaction is required.");

  let tx: JWSTransactionDecodedPayload;
  try {
    tx = await verifyFor((v) => v.verifyAndDecodeTransaction(jws));
  } catch (err) {
    logger.warn("verifyAppStorePurchase: invalid transaction", { uid, err: String(err) });
    throw new HttpsError("invalid-argument", "The App Store transaction could not be verified.");
  }

  const token = (tx.appAccountToken ?? "").toLowerCase();
  if (!token || token !== appAccountTokenFor(uid)) {
    throw new HttpsError("permission-denied", "Purchase belongs to another account.");
  }
  if (!tx.productId || !tx.originalTransactionId || !tx.transactionId) {
    throw new HttpsError("invalid-argument", "Incomplete transaction.");
  }

  const db = getDb();
  const pkgSnap = await packageForProduct(db, tx.productId, packageIdHint);
  if (!pkgSnap) throw new HttpsError("failed-precondition", "No package is sold with this App Store product.");
  const pkg = pkgSnap.data()!;
  const packageId = pkgSnap.id;

  // Settles the coupon reservation once the purchase is granted (or was granted before).
  const settleCoupon = async () => {
    const purchasedOfferId = tx.offerIdentifier ?? null;
    if (!reservationId) {
      if (await isCouponStoreOffer("ios", purchasedOfferId)) {
        logger.warn("verifyAppStorePurchase: coupon offer bought without reservation", {
          uid, offerId: purchasedOfferId, transactionId: tx.transactionId });
      }
      return undefined;
    }
    try {
      return await settleStoreCouponReservation({
        uid, reservationId, packageId, platform: "ios", purchasedOfferId,
        orderRef: `app_store:${tx.transactionId}`, gateway: "app_store",
      });
    } catch (err) {
      // The membership is already granted; the reservation expires on its own.
      logger.error("verifyAppStorePurchase: coupon settle failed", { uid, reservationId, err: String(err) });
      return undefined;
    }
  };

  const now = Date.now();
  const recurring = isSubscription(tx);
  const revoked = !!tx.revocationDate;
  const expiresMs = recurring
    ? (tx.expiresDate ?? 0)
    : (tx.purchaseDate ?? now) + durationDays(pkg.duration ?? "1m") * 86400000;
  const active = !revoked && expiresMs > now;

  const purchaseRef = db.collection(PURCHASES).doc(tx.originalTransactionId);
  const existing = await purchaseRef.get();
  if (existing.exists && existing.data()?.uid !== uid) {
    throw new HttpsError("permission-denied", "Purchase belongs to another account.");
  }
  // Same transaction already granted (restore / app relaunch) → nothing to do.
  if (existing.exists && existing.data()?.lastTransactionId === tx.transactionId) {
    const coupon = active ? await settleCoupon() : undefined;
    return { ok: true, active, alreadyProcessed: true, membershipExpiresAt: expiresMs, ...(coupon ? { coupon } : {}) };
  }
  if (!active) {
    // Expired or refunded history (e.g. from AppStore.sync) — acknowledge so the app can finish it.
    return { ok: true, active: false };
  }

  const expiresTs = Timestamp.fromMillis(expiresMs);
  const nowTs = Timestamp.now();
  const levelId = typeof pkg.levelId === "string" && pkg.levelId.trim() ? pkg.levelId.trim() : null;
  const amount = typeof tx.price === "number" ? tx.price / 1000 : (pkg.price ?? 0); // Apple: milli-units
  const currency = tx.currency ?? pkg.currency ?? "EUR";
  const subRef = existing.exists
    ? db.collection("subscriptions").doc(existing.data()!.subscriptionId)
    : db.collection("subscriptions").doc();
  const isRenewal = existing.exists;

  const batch = db.batch();
  batch.set(purchaseRef, {
    uid, packageId, productId: tx.productId, isRecurring: recurring,
    originalTransactionId: tx.originalTransactionId,
    lastTransactionId: tx.transactionId,
    environment: tx.environment ?? null,
    subscriptionId: subRef.id,
    expiresAt: expiresTs,
    updatedAt: FieldValue.serverTimestamp(),
    ...(existing.exists ? {} : { createdAt: FieldValue.serverTimestamp() }),
  }, { merge: true });
  batch.set(subRef, {
    uid,
    packageId,
    packageName: pkg.name ?? "",
    status: "active",
    trialStart: null,
    trialEnd: null,
    currentPeriodStart: Timestamp.fromMillis(tx.purchaseDate ?? now),
    currentPeriodEnd: expiresTs,
    cancelledAt: null,
    cancelAtPeriodEnd: false,
    gateway: "app_store",
    appStoreProductId: tx.productId,
    appStoreOriginalTransactionId: tx.originalTransactionId,
    appStoreTransactionId: tx.transactionId,
    amount,
    currency,
    isRecurring: recurring,
    isRenewal,
    updatedAt: FieldValue.serverTimestamp(),
    ...(existing.exists ? {} : { createdAt: FieldValue.serverTimestamp() }),
  }, { merge: true });
  batch.set(db.collection("payments").doc(), {
    uid,
    packageId,
    packageName: pkg.name ?? "",
    amount,
    currency,
    paymentType: recurring ? "recurring" : "one_time",
    status: "completed",
    gateway: "app_store",
    appStoreTransactionId: tx.transactionId,
    subscriptionId: subRef.id,
    isRenewal,
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });
  const userUpdate: Record<string, unknown> = {
    membership: "paid",
    membershipExpiresAt: expiresTs,
    lastPaymentAt: nowTs,
    updatedAt: nowTs,
  };
  if (levelId) userUpdate.levelId = levelId;
  batch.set(db.collection("users").doc(uid), userUpdate, { merge: true });
  await batch.commit();

  void writeAuditLog({
    adminUid: "app_store",
    category: "users",
    action: "PAYMENT_COMPLETED",
    targetId: uid,
    summary: `App Store purchase — package "${pkg.name ?? packageId}", expires ${new Date(expiresMs).toISOString()}`,
    details: { uid, packageId, productId: tx.productId, transactionId: tx.transactionId, environment: tx.environment },
  });

  const coupon = await settleCoupon();
  return { ok: true, active: true, membershipExpiresAt: expiresMs, ...(coupon ? { coupon } : {}) };
});

// ─── appStoreNotifications (App Store Server Notifications V2) ────────────────
// URL to enter in App Store Connect → App Information → App Store Server Notifications
// (Production and Sandbox, Version 2):
//   https://europe-west1-<project>.cloudfunctions.net/appStoreNotifications
// Apple retries for non-2xx responses, so only a bad signature returns 4xx.

export const appStoreNotifications = onRequest(async (req, res) => {
  if (req.method !== "POST") { res.status(405).send("POST only"); return; }
  const signedPayload = typeof req.body?.signedPayload === "string" ? req.body.signedPayload : "";
  if (!signedPayload) { res.status(400).send("missing signedPayload"); return; }

  let note;
  try {
    note = await verifyFor((v) => v.verifyAndDecodeNotification(signedPayload));
  } catch (err) {
    logger.warn("appStoreNotifications: bad signature", { err: String(err) });
    res.status(400).send("invalid");
    return;
  }

  const db = getDb();
  const uuid = note.notificationUUID ?? "";
  if (uuid) {
    const seen = db.collection(NOTIFICATIONS).doc(uuid);
    try {
      await seen.create({ type: note.notificationType ?? "", subtype: note.subtype ?? null, at: FieldValue.serverTimestamp() });
    } catch {
      res.status(200).send("duplicate");
      return;
    }
  }

  try {
    await handleNotification(db, note.notificationType, note.subtype, note.data?.signedTransactionInfo,
      note.data?.signedRenewalInfo);
    res.status(200).send("ok");
  } catch (err) {
    logger.error("appStoreNotifications: handling failed", { type: note.notificationType, err: String(err) });
    if (uuid) await db.collection(NOTIFICATIONS).doc(uuid).delete().catch(() => undefined);
    res.status(500).send("retry");
  }
});

async function handleNotification(
  db: Db,
  type: NotificationTypeV2 | string | undefined,
  subtype: Subtype | string | undefined,
  signedTx: string | undefined,
  signedRenewal: string | undefined,
): Promise<void> {
  if (type === NotificationTypeV2.TEST) { logger.info("appStoreNotifications: TEST received"); return; }
  if (!signedTx) return;

  const tx = await verifyFor((v) => v.verifyAndDecodeTransaction(signedTx));
  const renewal: JWSRenewalInfoDecodedPayload | null = signedRenewal
    ? await verifyFor((v) => v.verifyAndDecodeRenewalInfo(signedRenewal))
    : null;
  if (!tx.originalTransactionId) return;

  const purchaseRef = db.collection(PURCHASES).doc(tx.originalTransactionId);
  const purchaseSnap = await purchaseRef.get();
  if (!purchaseSnap.exists) {
    // The app reports new purchases itself through verifyAppStorePurchase.
    logger.info("appStoreNotifications: unknown originalTransactionId, ignored", { type, subtype });
    return;
  }
  const p = purchaseSnap.data()!;
  if (p.uid === DELETED_USER_MARKER) return;

  const now = Timestamp.now();
  const subRef = db.collection("subscriptions").doc(p.subscriptionId);
  const expiry = tx.expiresDate ? Timestamp.fromMillis(tx.expiresDate) : null;

  switch (type) {
    case NotificationTypeV2.SUBSCRIBED:
    case NotificationTypeV2.DID_RENEW:
    case NotificationTypeV2.OFFER_REDEEMED: {
      if (!expiry || tx.revocationDate) return;
      // Up/downgrades change the product → follow the package's level.
      const pkgSnap = await packageForProduct(db, tx.productId ?? "");
      const levelId = pkgSnap?.data()?.levelId;
      const isNewTx = p.lastTransactionId !== tx.transactionId;
      const batch = db.batch();
      batch.set(purchaseRef, {
        lastTransactionId: tx.transactionId, productId: tx.productId, expiresAt: expiry,
        ...(pkgSnap ? { packageId: pkgSnap.id } : {}), updatedAt: now,
      }, { merge: true });
      batch.set(subRef, {
        status: "active", currentPeriodEnd: expiry, cancelAtPeriodEnd: false, cancelledAt: null,
        appStoreProductId: tx.productId, appStoreTransactionId: tx.transactionId,
        ...(pkgSnap ? { packageId: pkgSnap.id, packageName: pkgSnap.data()?.name ?? "" } : {}),
        isRenewal: true, updatedAt: now,
      }, { merge: true });
      const userUpdate: Record<string, unknown> = { membership: "paid", membershipExpiresAt: expiry, updatedAt: now };
      if (typeof levelId === "string" && levelId.trim()) userUpdate.levelId = levelId.trim();
      batch.set(db.collection("users").doc(p.uid), userUpdate, { merge: true });
      if (isNewTx && type === NotificationTypeV2.DID_RENEW) {
        batch.set(db.collection("payments").doc(), {
          uid: p.uid, packageId: pkgSnap?.id ?? p.packageId, packageName: pkgSnap?.data()?.name ?? "",
          amount: typeof tx.price === "number" ? tx.price / 1000 : 0, currency: tx.currency ?? "EUR",
          paymentType: "recurring", status: "completed", gateway: "app_store",
          appStoreTransactionId: tx.transactionId, subscriptionId: p.subscriptionId, isRenewal: true,
          createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(),
        });
      }
      await batch.commit();
      return;
    }

    case NotificationTypeV2.DID_CHANGE_RENEWAL_STATUS: {
      const off = subtype === Subtype.AUTO_RENEW_DISABLED || renewal?.autoRenewStatus === 0;
      await subRef.set(off
        ? { status: "cancelled", cancelAtPeriodEnd: true, cancelledAt: now, updatedAt: now }
        : { status: "active", cancelAtPeriodEnd: false, cancelledAt: null, updatedAt: now }, { merge: true });
      return; // access runs until expiry either way
    }

    case NotificationTypeV2.DID_FAIL_TO_RENEW: {
      if (subtype === Subtype.GRACE_PERIOD && renewal?.gracePeriodExpiresDate) {
        const grace = Timestamp.fromMillis(renewal.gracePeriodExpiresDate);
        await subRef.set({ status: "past_due", currentPeriodEnd: grace, updatedAt: now }, { merge: true });
        await db.collection("users").doc(p.uid).set({ membershipExpiresAt: grace, updatedAt: now }, { merge: true });
      } else {
        await endMembership(db, p, "on_hold");
      }
      return;
    }

    case NotificationTypeV2.EXPIRED:
    case NotificationTypeV2.GRACE_PERIOD_EXPIRED:
      await endMembership(db, p, "expired");
      return;

    case NotificationTypeV2.REFUND:
    case NotificationTypeV2.REVOKE:
      await endMembership(db, p, "refunded");
      return;

    default:
      logger.info("appStoreNotifications: not handled", { type, subtype });
  }
}

/** Same rule as playBilling.endMembership: only drop to free if no other active subscription. */
async function endMembership(db: Db, p: FirebaseFirestore.DocumentData, status: string): Promise<void> {
  const now = Timestamp.now();
  await db.collection("subscriptions").doc(p.subscriptionId).set({ status, updatedAt: now }, { merge: true });
  const others = await db.collection("subscriptions")
    .where("uid", "==", p.uid).where("status", "in", ["active", "trialing"]).limit(1).get();
  if (others.empty) {
    await db.collection("users").doc(p.uid).set({ membership: "free", membershipExpiresAt: null, updatedAt: now }, { merge: true });
  }
}
