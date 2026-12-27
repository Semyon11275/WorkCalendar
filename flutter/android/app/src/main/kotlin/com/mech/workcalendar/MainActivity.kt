package com.mech.workcalendar

import android.database.sqlite.SQLiteDatabase
import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity(){
 private var scanResult: MethodChannel.Result? = null
 private var pending: Pair<File,MethodChannel.Result>? = null
 override fun configureFlutterEngine(engine: FlutterEngine){
  super.configureFlutterEngine(engine)
  MethodChannel(engine.dartExecutor.binaryMessenger,"workcalendar/pairing").setMethodCallHandler { call, result ->
   if (call.method == "savePair" || call.method == "loadPair" || call.method == "forgetPair") {
    try {
     val vault = PairVault(this)
     when(call.method) {
      "savePair" -> { vault.save(call.arguments as String); result.success(null) }
      "loadPair" -> result.success(vault.load())
      else -> { vault.clear(); result.success(null) }
     }
    } catch(e: Exception) {
     result.error("pairing","无法读写设备配对，请重新扫码",null)
    }
   } else if (call.method != "scan") result.notImplemented()
   else if (scanResult != null) result.error("busy","扫码正在进行中",null)
   else {
    scanResult=result
    try {
     startActivityForResult(Intent(this, PairScanner::class.java),7393)
    } catch(e:Exception) {
     scanResult=null
     result.error("scan","无法打开扫码窗口",null)
    }
   }
  }
  MethodChannel(engine.dartExecutor.binaryMessenger,"workcalendar/storage").setMethodCallHandler { c, r ->
   try {
    val file = File(c.argument<String>("path")!!).canonicalFile
    require(file.path.startsWith(filesDir.canonicalPath + File.separator))
    when(c.method){
     "install" -> {
      require(file==File(filesDir,".updates/update.apk") && file.isFile)
      @Suppress("DEPRECATION")
      val apk=packageManager.getPackageArchiveInfo(file.path,android.content.pm.PackageManager.GET_SIGNATURES)?:error("无法识别 APK")
      @Suppress("DEPRECATION")
      val own=packageManager.getPackageInfo(packageName,android.content.pm.PackageManager.GET_SIGNATURES)
      @Suppress("DEPRECATION")
      require(apk.packageName==packageName && apk.versionName==c.argument<String>("version") && apk.versionCode>own.versionCode && !own.signatures.isNullOrEmpty() && apk.signatures.contentEquals(own.signatures)){"包名、版本或签名不匹配"}
      val uri=androidx.core.content.FileProvider.getUriForFile(this,packageName+".clipboard",file)
      startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri,"application/vnd.android.package-archive").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
      r.success(true)
     }
     "copyImage" -> {
      require(file.isFile && file.parentFile?.name=="certificates")
      val uri=androidx.core.content.FileProvider.getUriForFile(this,packageName+".clipboard",file)
      val clip=android.content.ClipData.newUri(contentResolver,"WorkCalendar",uri)
      getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(clip)
      r.success(true)
     }
     "saveAs" -> {
      require(pending==null && file.isFile)
      val intent=Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
       addCategory(Intent.CATEGORY_OPENABLE)
       type="application/octet-stream"
       putExtra(Intent.EXTRA_TITLE,file.name)
      }
      startActivityForResult(intent, 7392)
      pending=Pair(file,r)
     }
     "ledger" -> {
      val write=c.argument<List<String>>("write")
      val value=SQLiteDatabase.openOrCreateDatabase(file,null).use { db ->
       db.execSQL("CREATE TABLE IF NOT EXISTS revisions(id INTEGER PRIMARY KEY, competitions TEXT NOT NULL, awards TEXT NOT NULL)")
       if(write!=null) {
        db.beginTransaction()
        try {
         db.execSQL("INSERT INTO revisions(competitions,awards) VALUES (?,?)",write.toTypedArray())
         db.execSQL("DELETE FROM revisions WHERE id <= (SELECT max(id)-20 FROM revisions)")
         db.setTransactionSuccessful()
        }finally{db.endTransaction()}
        write
       } else db.rawQuery("SELECT competitions, awards FROM revisions ORDER BY id DESC LIMIT 1",null).use { if (it.moveToFirst()) listOf(it.getString(0),it.getString(1)) else null }
      }
      r.success(value)
     }
     else -> r.notImplemented()
    }
   }catch(e:Exception){r.error("storage",e.message,null)}
  }
 }
 override fun onActivityResult(requestCode:Int,resultCode:Int,data:Intent?){
  super.onActivityResult(requestCode,resultCode,data)
  if(requestCode==7393){
   val result=scanResult
   scanResult=null
   if(resultCode==RESULT_FIRST_USER) result?.error("camera","请允许使用摄像头，或手动输入配对信息",null)
   else result?.success(if(resultCode==RESULT_OK)data?.getStringExtra("pair") else null)
   return
  }
  if(requestCode!=7392)return
  val (file,r)=pending?:return
  pending=null
  val uri=data?.data
  if(resultCode!=RESULT_OK || uri==null){r.success(false);return}
  Thread{
   try{contentResolver.openOutputStream(uri,"wt")!!.use { out -> file.inputStream().use { it.copyTo(out) } }
    runOnUiThread { r.success(true) }
   }catch(e:Exception){runOnUiThread { r.error("export",e.message,null) }}
  }.start()
 }
}
