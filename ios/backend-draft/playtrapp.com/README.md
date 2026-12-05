# playtrapp.com – universal link for coupons (NOT uploaded)

`https://playtrapp.com/?code=CODE` opens the iOS app on the subscription screen with the coupon
code prefilled (only when the app is installed; otherwise the web page opens as before).

Upload `.well-known/apple-app-site-association` to the playtrapp.com web root (fairco.hu cPanel),
without a file extension, served as `application/json`, over HTTPS, with no redirect.
Cloudflare: the path must not be cached with a wrong content type; purge after upload.
Only the bare `/` with a `code` query opens the app; every other page stays in Safari.

Check: `https://app-site-association.cdn-apple.com/a/v1/playtrapp.com` (Apple's CDN copy,
refreshes within ~24 h).

Upload only on the user's yes.
