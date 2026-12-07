package com.warwalking.app.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bluetooth
import androidx.compose.material.icons.filled.Key
import androidx.compose.material.icons.filled.Radar
import androidx.compose.material.icons.filled.Wifi
import androidx.compose.material.icons.filled.NetworkWifi
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.foundation.layout.width
import com.warwalking.app.ui.theme.GradientButton
import com.warwalking.app.ui.theme.IconTile
import com.warwalking.app.ui.theme.NightRadar
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.material3.TextButton
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.warwalking.app.ScanSettings
import com.warwalking.app.ScanSettingsStore
import com.warwalking.app.WigleCredentialStore

@Composable
fun SettingsScreen(
    viewModel: CredentialViewModel,
    isWalking: Boolean,
) {
    val state by viewModel.uiState.collectAsState()
    val context = LocalContext.current
    val appContext = context.applicationContext
    val focusManager = LocalFocusManager.current

    // Read once per visit (rememberSaveable keeps in-progress typing across
    // rotation); the credential store caches its encrypted prefs instance.
    var apiName by rememberSaveable { mutableStateOf(WigleCredentialStore.getApiName(appContext) ?: "") }
    var apiToken by rememberSaveable { mutableStateOf(WigleCredentialStore.getApiToken(appContext) ?: "") }
    val signedIn by WigleCredentialStore.signedIn(appContext).collectAsState()
    val username = remember(signedIn) { if (signedIn == true) WigleCredentialStore.getUsername(appContext) else null }
    val scanSettings by ScanSettingsStore.settings(appContext).collectAsState()

    fun submit() {
        focusManager.clearFocus()
        viewModel.verifyAndSave(apiName, apiToken)
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            // Keeps "Verify & Save" and its result above the keyboard.
            .imePadding()
            .padding(horizontal = 16.dp, vertical = 4.dp)
    ) {
      SettingsCard(
          "WiGLE Account", Icons.Default.Key, NightRadar.Cyan,
          subtitle = "Get your API Name and Token from wigle.net -> Account. This is not your website password.",
      ) {
        Spacer(modifier = Modifier.height(4.dp))

        if (signedIn == true) {
            Text(
                "Signed in${username?.let { " as $it" } ?: ""}",
                color = NightRadar.Green
            )
            Spacer(modifier = Modifier.height(8.dp))
            OutlinedButton(onClick = {
                viewModel.signOut()
                apiName = ""
                apiToken = ""
            }) { Text("Sign Out") }
            Spacer(modifier = Modifier.height(16.dp))
        }

        OutlinedTextField(
            value = apiName, onValueChange = { apiName = it },
            label = { Text("WiGLE API Name") }, modifier = Modifier.fillMaxWidth(),
            singleLine = true,
            keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Next),
        )
        Spacer(modifier = Modifier.height(8.dp))
        OutlinedTextField(
            value = apiToken, onValueChange = { apiToken = it },
            label = { Text("WiGLE API Token") },
            visualTransformation = PasswordVisualTransformation(),
            modifier = Modifier.fillMaxWidth(),
            singleLine = true,
            // Password type keeps the keyboard from learning the token; Done submits.
            keyboardOptions = KeyboardOptions(
                keyboardType = KeyboardType.Password,
                autoCorrectEnabled = false,
                imeAction = ImeAction.Done,
            ),
            keyboardActions = KeyboardActions(onDone = { submit() }),
        )
        Spacer(modifier = Modifier.height(16.dp))

        GradientButton(
            "Verify & Save",
            onClick = { submit() },
            enabled = state !is CredentialUiState.Loading,
            modifier = Modifier.fillMaxWidth()
        )

        when (val current = state) {
            is CredentialUiState.Loading -> {
                Spacer(modifier = Modifier.height(12.dp))
                CircularProgressIndicator()
            }
            is CredentialUiState.Success -> {
                Spacer(modifier = Modifier.height(12.dp))
                Text("Credentials verified and saved.", color = MaterialTheme.colorScheme.primary)
            }
            is CredentialUiState.Error -> {
                Spacer(modifier = Modifier.height(12.dp))
                Text(current.errorMessage, color = MaterialTheme.colorScheme.error)
            }
            is CredentialUiState.Idle -> Unit
        }
      }

      WigleUploadSettingsSection()
      ShareCardSettingsSection()

      SettingsCard(
          "Scanning", Icons.Default.Radar, NightRadar.Green,
          subtitle = if (isWalking) "Changes apply to the walk in progress right away. Networks from a band you turn off aren't logged or uploaded."
          else "Networks from a band you turn off aren't logged or uploaded.",
      ) {

        fun update(settings: ScanSettings) = ScanSettingsStore.save(appContext, settings)

        ScanToggleRow("2.4GHz Wi-Fi scanning", scanSettings.scan24GHz, Icons.Default.Wifi, NightRadar.Band24) {
            update(scanSettings.copy(scan24GHz = it))
        }
        ScanToggleRow("5/6GHz Wi-Fi scanning", scanSettings.scan5GHz, Icons.Default.NetworkWifi, NightRadar.Band5) {
            update(scanSettings.copy(scan5GHz = it))
        }
        ScanToggleRow("Bluetooth Low Energy discovery", scanSettings.scanBluetoothLe, Icons.Default.Bluetooth, NightRadar.BandBle) {
            update(scanSettings.copy(scanBluetoothLe = it))
        }
        Spacer(Modifier.height(4.dp))
        Text(
            "The phone scans Wi-Fi every 30 s: Android allows an app 4 scans per 2 minutes. " +
                "Turning off Developer options > \"Wi-Fi scan throttling\" lets it scan every 10 s. " +
                "With the screen off, the phone's own BLE scan only logs common device makers " +
                "(Apple, Samsung, Google, Microsoft and a few more); the Pi scanner logs all BLE.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
      }

        GpsSettingsSection()
        ScannerSection()
        UnitsSection()
        StravaSection()
        PocketNomadCard()
        val introContext = LocalContext.current
        TextButton(onClick = { IntroPref.show(introContext) }) { Text("Show intro again", color = NightRadar.Cyan) }
        Spacer(modifier = Modifier.height(24.dp))
    }
}

@Composable
private fun ScanToggleRow(label: String, checked: Boolean, icon: ImageVector, tint: Color, onCheckedChange: (Boolean) -> Unit) {
    // The whole row is the switch: one TalkBack node ("2.4GHz Wi-Fi scanning,
    // switch, on") and one big touch target, instead of an unlabeled switch.
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .toggleable(value = checked, role = Role.Switch, onValueChange = onCheckedChange)
            .padding(vertical = 8.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        IconTile(icon, tint, size = 30.dp)
        Spacer(Modifier.width(12.dp))
        Text(label, modifier = Modifier.weight(1f).padding(end = 12.dp))
        Switch(checked = checked, onCheckedChange = null)
    }
}
