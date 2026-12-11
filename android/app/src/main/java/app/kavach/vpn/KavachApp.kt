package app.kavach.vpn

import android.app.Application
import android.util.Log
import com.wireguard.android.backend.GoBackend
import com.wireguard.android.backend.Tunnel
import com.wireguard.config.Config
import java.io.File

/** The single WireGuard tunnel used by the app. */
class KavachTunnel : Tunnel {
    @Volatile
    var state: Tunnel.State = Tunnel.State.DOWN
        private set
    @Volatile
    var listener: ((Tunnel.State) -> Unit)? = null

    override fun getName(): String = "kavach"

    override fun onStateChange(newState: Tunnel.State) {
        state = newState
        listener?.invoke(newState)
    }
}

/** Stores the server config (from QR code / file) in the app's private storage. */
object ConfigStore {
    private fun file(app: Application) = File(app.filesDir, "kavach.conf")

    fun save(app: Application, text: String): Config {
        val config = Config.parse(text.byteInputStream())   // throws if invalid
        file(app).writeText(text)
        return config
    }

    fun load(app: Application): Config? {
        val f = file(app)
        if (!f.exists()) return null
        return try {
            f.inputStream().use { Config.parse(it) }
        } catch (e: Exception) {
            Log.e("Kavach", "Saved config is invalid", e)
            null
        }
    }
}

class KavachApp : Application() {
    lateinit var backend: GoBackend
        private set
    val tunnel = KavachTunnel()

    override fun onCreate() {
        super.onCreate()
        instance = this
        backend = GoBackend(this)

        // Android "Always-on VPN" starts the VPN service by itself (at boot, or when
        // the system restarts it). Bring the tunnel up with the saved config then.
        GoBackend.setAlwaysOnCallback {
            Thread {
                try {
                    val config = ConfigStore.load(this) ?: return@Thread
                    backend.setState(tunnel, Tunnel.State.UP, config)
                } catch (e: Exception) {
                    Log.e("Kavach", "Always-on start failed", e)
                }
            }.start()
        }
    }

    companion object {
        lateinit var instance: KavachApp
            private set
    }
}
