package com.example.wound_app

import android.os.Handler
import io.flutter.view.TextureRegistry
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

/** Flutter 的 Texture 只能在主執行緒建立。從背景執行緒呼叫，會等到建立完成。 */
fun Handler.createTexture(textures: TextureRegistry): TextureRegistry.SurfaceTextureEntry {
    val created = CompletableFuture<TextureRegistry.SurfaceTextureEntry>()
    post {
        try {
            created.complete(textures.createSurfaceTexture())
        } catch (e: Exception) {
            created.completeExceptionally(e)
        }
    }
    return created.get(5, TimeUnit.SECONDS)
}
