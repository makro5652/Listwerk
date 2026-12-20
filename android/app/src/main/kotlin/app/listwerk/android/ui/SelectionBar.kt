package app.listwerk.android.ui

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.DriveFileMove
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.WbSunny
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import app.listwerk.android.R
import app.listwerk.core.TaskList

/** Kopfzeile im Auswahlmodus (langes Drücken auf einen Eintrag): Sammelaktionen für alle markierten Einträge. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SelectionTopBar(vm: MainViewModel, lists: List<TaskList>) {
    val selected by vm.selected.collectAsState()
    var moveMenu by remember { mutableStateOf(false) }
    TopAppBar(
        title = { Text(pluralStringResource(R.plurals.selected_count, selected.size, selected.size)) },
        navigationIcon = {
            IconButton(onClick = vm::clearSelection) { Icon(Icons.Default.Close, stringResource(R.string.action_cancel)) }
        },
        actions = {
            IconButton(onClick = vm::doneSelected) { Icon(Icons.Default.CheckCircle, stringResource(R.string.action_complete)) }
            IconButton(onClick = vm::importantSelected) { Icon(Icons.Default.Star, stringResource(R.string.priority_high)) }
            IconButton(onClick = vm::myDaySelected) { Icon(Icons.Default.WbSunny, stringResource(R.string.smart_my_day)) }
            IconButton(onClick = { moveMenu = true }) { Icon(Icons.AutoMirrored.Filled.DriveFileMove, stringResource(R.string.move_to)) }
            DropdownMenu(expanded = moveMenu, onDismissRequest = { moveMenu = false }) {
                for (l in lists.filter { it.canWrite }) DropdownMenuItem(
                    text = { Text(l.name) },
                    onClick = { moveMenu = false; vm.moveSelected(l.href) },
                )
            }
            IconButton(onClick = vm::deleteSelected) { Icon(Icons.Default.Delete, stringResource(R.string.action_delete)) }
        },
        colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.secondaryContainer),
    )
}
