package app.listwerk.android.ui

import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.List
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.*
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.listwerk.android.R
import app.listwerk.android.data.AppPrefs
import app.listwerk.core.TaskList
import kotlin.math.*

private val ink = Color(0xFF183454)
private val silver = Brush.verticalGradient(listOf(Color.White,Color(0xFFE8F0F7),Color(0xFFC4D3E2)))
private val gel = Brush.verticalGradient(0f to Color(0xFF57B2FF),.49f to Color(0xFF146CD2),.51f to Color(0xFF0855B7),1f to Color(0xFF2184DE))


@Composable
fun AquaDock(selection:String, select:(String)->Unit, open:()->Unit) {
    Row(Modifier.fillMaxWidth().background(silver).navigationBarsPadding().padding(6.dp)) {
        for(id in listOf(AppPrefs.MY_DAY,AppPrefs.PLANNED,"",AppPrefs.IMPORTANT)) {
            val item=smartLists.find { it.id==id }
            val active=selection==id || (id.isEmpty() && selection !in listOf(AppPrefs.MY_DAY,AppPrefs.PLANNED,AppPrefs.IMPORTANT))
            Column(Modifier.weight(1f).clip(RoundedCornerShape(16.dp))
                .clickable { if(id.isEmpty()) open() else select(id) }.padding(vertical=4.dp),
                horizontalAlignment=Alignment.CenterHorizontally) {
                Box(Modifier.size(60.dp,32.dp).clip(CircleShape).then(if(active) Modifier.background(gel) else Modifier),contentAlignment=Alignment.Center) {
                    Icon(item?.icon ?: Icons.Default.List,null,tint=if(active) Color.White else ink)
                }
                Text(stringResource(item?.name ?: R.string.aqua_lists),color=ink,style=MaterialTheme.typography.labelMedium,maxLines=1,overflow=TextOverflow.Ellipsis)
            }
        }
    }
}

@Composable
fun AquaProgress(done:Int,total:Int) {
    val fraction=if(total==0) 0f else done.toFloat()/total
    Row(Modifier.fillMaxWidth().padding(horizontal=12.dp,vertical=6.dp).clip(RoundedCornerShape(22.dp))
        .background(Brush.linearGradient(listOf(Color(0xFFE0F4FF),Color(0xFFB3D9FF))))
        .padding(horizontal=20.dp,vertical=14.dp),verticalAlignment=Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(stringResource(R.string.aqua_progress,done,total),color=ink,fontWeight=FontWeight.SemiBold)
            Spacer(Modifier.height(9.dp))
            Box(Modifier.fillMaxWidth().height(9.dp).clip(CircleShape).background(Color.White)) {
                Box(Modifier.fillMaxWidth(fraction).fillMaxHeight().background(gel))
            }
        }
        Spacer(Modifier.width(20.dp))
        Canvas(Modifier.size(52.dp)) {
            val blue=Color(0xFF1665AD)
            val w=size.width
            val h=size.height
            for(i in 0..6) {
                val a=PI*i/6
                fun ray(r:Float)=androidx.compose.ui.geometry.Offset(w*(.5f+r*cos(a).toFloat()),h*(.63f-r*sin(a).toFloat()))
                drawLine(blue,ray(.35f),ray(.44f),2.dp.toPx(),StrokeCap.Round)
            }
            drawArc(gel,180f,180f,true,androidx.compose.ui.geometry.Offset(w*.23f,h*.36f),androidx.compose.ui.geometry.Size(w*.54f,h*.54f))
            for(i in 0..1) drawLine(blue,androidx.compose.ui.geometry.Offset(w*(.12f+i*.13f),h*(.75f+i*.12f)),androidx.compose.ui.geometry.Offset(w*(.88f-i*.13f),h*(.75f+i*.12f)),2.dp.toPx(),StrokeCap.Round)
        }
    }
}
