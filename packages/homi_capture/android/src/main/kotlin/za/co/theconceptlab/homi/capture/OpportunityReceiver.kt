package za.co.theconceptlab.homi.capture

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import com.google.android.gms.location.*
import io.flutter.plugin.common.MethodChannel

/** No coordinates or route history leave the Android geofencing API.
 * Fail closed if there is no live session to check identity and fresh tasks. */
class OpportunityReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val event=GeofencingEvent.fromIntent(intent) ?: return
        if(event.hasError() || event.geofenceTransition != Geofence.GEOFENCE_TRANSITION_DWELL)return
        deliver?.invoke(event.triggeringGeofences.orEmpty().map { it.requestId })
    }

    companion object {
        var deliver: ((List<String>) -> Unit)? = null
        @SuppressLint("MissingPermission")
        fun replace(context: Context, rows: List<*>,result: MethodChannel.Result){
            val client=LocationServices.getGeofencingClient(context)
            val flags=PendingIntent.FLAG_UPDATE_CURRENT or
                (if(Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            val intent=PendingIntent.getBroadcast(context,4410,Intent(context,OpportunityReceiver::class.java),flags)
            val fences=rows.take(20).map { raw ->
                val row=raw as Map<*,*>
                Geofence.Builder().setRequestId(row["id"] as String)
                    .setCircularRegion(row["lat"] as Double,row["lon"] as Double,200f)
                    .setLoiteringDelay(120000)
                    .setExpirationDuration(Geofence.NEVER_EXPIRE)
                    .setTransitionTypes(Geofence.GEOFENCE_TRANSITION_DWELL).build()
            }
            fun failure() = result.error("fences","Check background location permission and Google Play services.",null)
            client.removeGeofences(intent).addOnCompleteListener { removed ->
                if(!removed.isSuccessful){failure();return@addOnCompleteListener}
                if(fences.isEmpty()){result.success(null);return@addOnCompleteListener}
                val request=GeofencingRequest.Builder().setInitialTrigger(GeofencingRequest.INITIAL_TRIGGER_DWELL)
                    .addGeofences(fences).build()
                try {
                    client.addGeofences(request,intent).addOnSuccessListener { result.success(null) }.addOnFailureListener {failure()}
                }catch(_:SecurityException){failure()}
            }
        }
    }
}
