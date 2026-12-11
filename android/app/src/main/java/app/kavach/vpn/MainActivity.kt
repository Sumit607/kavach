package app.kavach.vpn

import android.app.Activity
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Color
import android.net.VpnService
import android.os.Bundle
import android.provider.Settings
import android.widget.Button
import android.widget.TextView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import com.google.android.material.button.MaterialButton
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import com.wireguard.android.backend.Tunnel
import java.net.HttpURLConnection
import java.net.URL

class MainActivity : AppCompatActivity() {

    private val app get() = KavachApp.instance

    private lateinit var connectBtn: MaterialButton
    private lateinit var statusText: TextView
    private lateinit var serverText: TextView
    private lateinit var ipText: TextView
    private lateinit var versionText: TextView
    @Volatile private var busy = false

    private val vpnPermission =
        registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { r ->
            if (r.resultCode == Activity.RESULT_OK) setTunnel(true)
            else toast("VPN permission is needed to connect")
        }

    private val scanQr = registerForActivityResult(ScanContract()) { result ->
        result.contents?.let { importConfig(it) }
    }

    private val pickFile =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri == null) return@registerForActivityResult
            try {
                val text = contentResolver.openInputStream(uri)!!.bufferedReader().use { it.readText() }
                importConfig(text)
            } catch (e: Exception) {
                toast("Couldn't read that file")
            }
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        connectBtn = findViewById(R.id.connect)
        statusText = findViewById(R.id.status)
        serverText = findViewById(R.id.server)
        ipText = findViewById(R.id.ip)
        versionText = findViewById(R.id.version)

        versionText.text = "Kavach v${BuildConfig.VERSION_NAME} · tap to check for updates"
        versionText.setOnClickListener { Updater.check(this, silent = false) }

        connectBtn.setOnClickListener { onConnectClicked() }
        findViewById<Button>(R.id.scan).setOnClickListener {
            scanQr.launch(
                ScanOptions()
                    .setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                    .setPrompt("Scan the QR code from your Kavach server")
                    .setBeepEnabled(false)
                    .setOrientationLocked(false)
            )
        }
        findViewById<Button>(R.id.importFile).setOnClickListener {
            pickFile.launch(arrayOf("*/*"))
        }
        findViewById<Button>(R.id.killSwitch).setOnClickListener {
            AlertDialog.Builder(this)
                .setTitle("Turn on the kill switch")
                .setMessage("On the next screen tap the ⚙ next to Kavach VPN and turn on:\n\n" +
                        "• Always-on VPN\n• Block connections without VPN\n\n" +
                        "Then nothing can leave your phone outside the VPN, and Kavach reconnects by itself after a restart.")
                .setPositiveButton("Open settings") { _, _ ->
                    startActivity(Intent(Settings.ACTION_VPN_SETTINGS))
                }
                .setNegativeButton("Cancel", null)
                .show()
        }

        app.tunnel.listener = { runOnUiThread { refresh() } }
        Updater.check(this, silent = true)
    }

    override fun onResume() {
        super.onResume()
        refresh()
    }

    override fun onDestroy() {
        app.tunnel.listener = null
        super.onDestroy()
    }

    private fun isUp(): Boolean = try {
        app.backend.getState(app.tunnel) == Tunnel.State.UP
    } catch (e: Exception) {
        false
    }

    private fun refresh() {
        val config = ConfigStore.load(app)
        val up = isUp()
        val endpoint = config?.peers?.firstOrNull()?.endpoint?.orElse(null)
        serverText.text = if (endpoint != null) "Server: ${endpoint.host}" else "No server yet — scan your QR code below"

        when {
            busy -> {
                statusText.text = "Working…"
                connectBtn.text = "…"
            }
            up -> {
                statusText.text = "PROTECTED"
                statusText.setTextColor(Color.parseColor("#2ECC71"))
                connectBtn.text = "DISCONNECT"
                connectBtn.backgroundTintList = ColorStateList.valueOf(Color.parseColor("#2ECC71"))
            }
            else -> {
                statusText.text = "NOT PROTECTED"
                statusText.setTextColor(Color.parseColor("#E74C3C"))
                connectBtn.text = "CONNECT"
                connectBtn.backgroundTintList = ColorStateList.valueOf(Color.parseColor("#3D5AFE"))
                ipText.text = ""
            }
        }
        connectBtn.isEnabled = !busy && config != null
    }

    private fun onConnectClicked() {
        if (isUp()) {
            setTunnel(false)
            return
        }
        if (ConfigStore.load(app) == null) {
            toast("Scan your server's QR code first")
            return
        }
        val permission = VpnService.prepare(this)
        if (permission != null) vpnPermission.launch(permission) else setTunnel(true)
    }

    private fun setTunnel(up: Boolean) {
        busy = true
        refresh()
        Thread {
            val error = try {
                if (up) {
                    val config = ConfigStore.load(app) ?: throw Exception("No server config")
                    app.backend.setState(app.tunnel, Tunnel.State.UP, config)
                } else {
                    app.backend.setState(app.tunnel, Tunnel.State.DOWN, null)
                }
                null
            } catch (e: Exception) {
                e.message ?: e.toString()
            }
            busy = false
            runOnUiThread {
                refresh()
                if (error != null) toast("Couldn't ${if (up) "connect" else "disconnect"}: $error")
                if (up && error == null) showPublicIp()
            }
        }.start()
    }

    private fun showPublicIp() {
        ipText.text = "Checking your visible IP…"
        Thread {
            val ip = try {
                val c = URL("https://api.ipify.org").openConnection() as HttpURLConnection
                c.connectTimeout = 8000
                c.readTimeout = 8000
                c.inputStream.bufferedReader().use { it.readText().trim() }
            } catch (e: Exception) {
                null
            }
            runOnUiThread {
                ipText.text = if (ip != null) "Websites now see: $ip" else ""
            }
        }.start()
    }

    private fun importConfig(text: String) {
        try {
            val wasUp = isUp()
            ConfigStore.save(app, text.trim() + "\n")
            toast("Server added ✔")
            refresh()
            if (wasUp) setTunnel(true)   // switch to the new server
        } catch (e: Exception) {
            AlertDialog.Builder(this)
                .setTitle("Not a Kavach config")
                .setMessage("That QR code or file isn't a valid VPN config.\n\n${e.message ?: ""}")
                .setPositiveButton("OK", null)
                .show()
        }
    }

    private fun toast(msg: String) = Toast.makeText(this, msg, Toast.LENGTH_LONG).show()
}
