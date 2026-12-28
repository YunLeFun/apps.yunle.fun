package `fun`.yunle.apps.ui.account

import android.content.ContentResolver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import java.io.ByteArrayOutputStream

internal data class AvatarSelection(val jpeg: ByteArray, val preview: Bitmap)

/** Bound decoded pixels and re-encode the square crop without EXIF location metadata. */
internal fun prepareAvatar(resolver: ContentResolver, uri: Uri): AvatarSelection {
    val options = BitmapFactory.Options().apply {
        inJustDecodeBounds = true
        inSampleSize = 1
    }
    resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) }
    require(options.outWidth in 1..16384 && options.outHeight in 1..16384)
    while (maxOf(options.outWidth, options.outHeight) / options.inSampleSize > 1536) options.inSampleSize *= 2
    options.inJustDecodeBounds = false
    val bitmap = requireNotNull(resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) })
    val size = minOf(bitmap.width, bitmap.height)
    val square = Bitmap.createBitmap(bitmap, (bitmap.width - size) / 2, (bitmap.height - size) / 2, size, size)
    val result = Bitmap.createScaledBitmap(square, 512, 512, true)
    return ByteArrayOutputStream().use {
        check(result.compress(Bitmap.CompressFormat.JPEG, 90, it))
        AvatarSelection(it.toByteArray(), result)
    }
}
