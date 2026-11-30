# Drepy database setup

Run `workout_uploads.sql` once in the configured project's Supabase SQL Editor. It creates a private photo bucket and a workout table with per-account access policies. It leaves legacy photos and sessions in place.

In Authentication, enable email/password, disable public signups for a private deployment, and create accounts for approved users. Sign in from Drepy's Bluetooth menu → Database. Before starting a workout, enable automatic upload for that session. Drepy uploads on completion. If it fails, return to Database to retry or discard the pending workout. The app holds a single prepared workout and the sign-in in memory. An interrupted upload can be retried while the app stays open. A failed upload can leave its photo in the private bucket.

For a deletion request, the project administrator can remove the user's workout rows and photos from their UUID folder in Storage. Check legacy data separately. Before App Store submission, update App Privacy answers for the data sent to Supabase, including email, fitness data, photos, and account identifier.
