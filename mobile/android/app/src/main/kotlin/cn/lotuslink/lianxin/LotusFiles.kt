@file:Suppress("DEPRECATION")
package cn.lotuslink.lianxin

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

// User-visible names are never used as paths. Both ends derive the key from
// the authenticated author and a per-message random identifier.
internal fun attachment(ctx:Context,key:String):File{
    require(key.matches(Regex("[0-9a-f]{64}")))
    return File(File(ctx.filesDir,"transfers").apply{mkdirs()},"$key.bin")
}

internal class LotusFiles(private val a:MainActivity) {
    companion object {
        const val PERMISSION=904
        private const val PICK=905
        private const val RESERVE=128L*1024*1024
    }
    private var reply:MethodChannel.Result?=null
    private var mode=""
    private var key=""
    private var moment:String?=null
    private var capture:File?=null
    private var session:Any?=null
    private val resolver=a.contentResolver
    private fun finish(data:Any?=null,error:String?=null){
        val target=reply
        reply=null
        session=null
        capture?.delete()
        capture=null
        if(error==null)target?.success(data) else target?.error("ATTACHMENT",error,null)
    }
    fun detach(){finish()}
    fun handle(c:MethodCall,r:MethodChannel.Result){
        if(c.method=="storage"){r.success((a.filesDir.usableSpace-RESERVE).coerceAtLeast(0L));return}
        if(reply!=null){r.error("BUSY","Wait for the previous selection to finish",null);return}
        reply=r
        session=Membership.session
        try{
            moment=null
            key=c.argument<String>("key")!!
            val local=attachment(a,key)
            when(c.method){
                "watchAttachment"->{
                    require(local.isFile)
                    a.startActivity(Intent(a,MovieActivity::class.java)
                        .putExtra("attachment",true).putExtra("clip",key))
                    finish()
                }
                "exportAttachment"->{
                    require(local.isFile)
                    mode="export"
                    val name=c.argument<String>("name")!!
                    val mime=android.webkit.MimeTypeMap.getSingleton()
                        .getMimeTypeFromExtension(name.substringAfterLast('.',"").lowercase())
                    launch(Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                        .setType(mime?:"application/octet-stream").putExtra(Intent.EXTRA_TITLE,name))
                }
                else->{
                    mode=c.argument<String>("source")!!
                    moment=c.argument<String>("clip")
                    when(mode){
                        "album"->{
                            if(Build.VERSION.SDK_INT>=30 &&
                                runCatching{launch(Intent(MediaStore.ACTION_PICK_IMAGES).apply{
                                    if(moment!=null)putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX,9)
                                })}.isSuccess)return
                            val mixed=Intent(Intent.ACTION_PICK).setType("*/*").apply{
                                putExtra(Intent.EXTRA_MIME_TYPES,arrayOf("image/*","video/*"))
                                if(moment!=null)putExtra(Intent.EXTRA_ALLOW_MULTIPLE,true)
                            }
                            if(runCatching{launch(mixed)}.isSuccess)return
                            // Some legacy galleries silently ignore the mixed
                            // MIME filter. Ask for a single album type instead.
                            finish(mapOf("chooseType" to true))
                        }
                        "images","videos"->{
                            val photo=mode=="images"
                            val uri=if(photo)MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                                else MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                            launch(Intent(Intent.ACTION_PICK).setDataAndType(uri,if(photo)"image/*" else "video/*").apply{
                                if(photo && moment!=null)putExtra(Intent.EXTRA_ALLOW_MULTIPLE,true)
                            })
                        }
                        "document"->launch(Intent(Intent.ACTION_OPEN_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"))
                        "capture"->{
                            if(a.checkSelfPermission(Manifest.permission.CAMERA)==PackageManager.PERMISSION_GRANTED)permission()
                            else a.requestPermissions(arrayOf(Manifest.permission.CAMERA,Manifest.permission.RECORD_AUDIO),PERMISSION)
                        }
                        else->finish()
                    }
                }
            }
        }catch(_:Exception){finish(error="Check that Gallery, Camera, or Files app is available")}
    }
    private fun launch(intent:Intent){
        a.startActivityForResult(intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),PICK)
    }
    fun permission(){
        if(reply==null)return
        if(!Membership.permits(session)){finish();return}
        if(a.checkSelfPermission(Manifest.permission.CAMERA)!=PackageManager.PERMISSION_GRANTED){
            finish(error="Allow camera permission before capturing");return
        }
        try{
            launch(Intent(a,CaptureActivity::class.java).putExtra("moments",moment!=null))
        }catch(_:Exception){finish(error="Failed to open camera app")}
    }
    fun returned(code:Int,result:Int,intent:Intent?):Boolean{
        if(code!=PICK)return false
        val callback=reply?:return true
        val owner=session
        if(owner==null || !Membership.permits(owner) || result!=Activity.RESULT_OK){finish();return true}
        val current=mode
        val clip=moment
        val selected=mutableListOf<Uri>()
        if(current=="capture"){
            val name=intent?.getStringExtra("name")?:""
            if(!name.matches(Regex("(shot|film)-[0-9]+\\.(jpg|mp4)"))){finish(error="Failed to read captured media");return true}
            val file=File(File(a.cacheDir,"capture"),name)
            capture=file
            if(!file.isFile||file.length()==0L){finish(error="Please capture again");return true}
            selected.add(FileProvider.getUriForFile(a,a.packageName+".capture",file))
        }else{
            val list=intent?.clipData
            if(list!=null && list.itemCount>0){
                if(list.itemCount>9){finish(error="Select up to 9 photos at a time");return true}
                for(i in 0 until list.itemCount)list.getItemAt(i).uri?.let{selected.add(it)}
            }else intent?.data?.let{selected.add(it)}
        }
        if(selected.isEmpty() || selected.any{it.scheme!="content"} || (clip==null && selected.size!=1)){finish(error="Please select the file again");return true}
        val uri=selected.first()
        val output=attachment(a,key)
        Thread {
            try{
                check(Membership.permits(owner))
                val value:Any=when(current){
                    "export"->{
                        resolver.openOutputStream(uri,"wt")!!.use { dst ->
                            output.inputStream().use { src ->
                                val buf=ByteArray(128*1024)
                                while (true) {
                                    val n=src.read(buf)
                                    if(n<0)break
                                    check(Membership.permits(owner))
                                    dst.write(buf,0,n)
                                }
                            }
                        }
                        true
                    }
                    else->{
                        if(current=="document")importFile(uri,output,false,null,owner)
                        else{
                            val types=selected.map{resolver.getType(it).orEmpty()}
                            val movie=types.any{it.startsWith("video/")}||current=="videos"
                            if(movie&&selected.size!=1)error("Select 1 video or up to 9 photos")
                            if(movie && clip!=null)readMomentVideo(a,clip,uri,owner)
                            else if(movie)importFile(uri,output,true,if(current=="capture")"Video_${System.currentTimeMillis()}.mp4" else null,owner)
                            else if(types.any{!it.startsWith("image/")} && current!="images")error("Choose a photo or video from Gallery")
                            else if(clip!=null)mapOf("photos" to selected.map{a.readPhoto(it)})
                            else mapOf("photo" to a.readPhoto(uri))
                        }
                    }
                }
                a.runOnUiThread{
                    if(reply===callback && Membership.permits(owner))finish(value)
                    else {
                        if(current!="export")output.delete()
                        if(reply===callback)finish()
                    }
                }
            }catch(e:Exception){
                val reason=when(e.message){
                    "Select 1 video or up to 9 photos","Select up to 9 photos at a time","Video exceeds 32 MB — choose a shorter clip","Video must be 60 seconds or shorter","Insufficient device storage","Choose a photo or video from Gallery"->e.message
                    else->if(current=="export")"Failed to save file" else "Failed to read file — check storage"
                }
                a.runOnUiThread{if(reply===callback)finish(error=reason)}
            }
        }.start()
        return true
    }
    private fun importFile(uri:Uri,dst:File,video:Boolean,captured:String?,owner:Any):Map<String,Any>{
        var name=if(video)"video.mp4" else "file"
        var expected=-1L
        runCatching{
            resolver.query(uri,arrayOf(OpenableColumns.DISPLAY_NAME,OpenableColumns.SIZE),null,null,null)
                ?.use{c->if(c.moveToFirst()){
                    c.getColumnIndex(OpenableColumns.DISPLAY_NAME).takeIf{it>=0}?.let{name=c.getString(it)?:name}
                    c.getColumnIndex(OpenableColumns.SIZE).takeIf{it>=0&&!c.isNull(it)}?.let{expected=c.getLong(it)}
                }}
        }
        name=(captured?:name).replace(Regex("[/\\\\\\p{Cc}\\p{Cf}]"),"_").trim().takeLast(220)
        if(name.isBlank() || name=="." || name=="..")name="file"
        check(expected<=0 || dst.parentFile!!.usableSpace-RESERVE>expected){"Insufficient device storage"}
        val part=File(dst.path+".import")
        val hash=MessageDigest.getInstance("SHA-256")
        var total=0L
        try{
            resolver.openInputStream(uri)!!.use{src->
                part.outputStream().use{out->
                    val buf=ByteArray(128*1024)
                    var next=0L
                    while(true){
                        val n=src.read(buf)
                        if(n<0)break
                        check(Membership.permits(owner))
                        total+=n
                        if(total>=next){
                            check(part.usableSpace>RESERVE){"Insufficient device storage"}
                            next=total+4194304
                        }
                        hash.update(buf,0,n)
                        out.write(buf,0,n)
                    }
                }
            }
            check((expected<=0 || expected==total) && (!video || total>0))
            check(Membership.permits(owner) && !dst.exists() && part.renameTo(dst))
            return mapOf("name" to name,"size" to total,"sha" to hash.digest().joinToString(""){"%02x".format(it)},
                "kind" to if(video)"video" else "file")
        }finally{part.delete()}
    }
}
