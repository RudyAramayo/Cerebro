# Set up and verify network announcements

December 21, 2026 · Cerebro 6.0 development build · Requires ROB Viper with Network watch on the same Mac.

ROB Viper’s background scanner checks the Mac’s current IPv4 route while the user is signed in and the Mac is awake. It speaks through the Mac’s selected audio output using local speech. The operator can close the status window and disconnect the display. Check the output again after unplugging a display that carries audio.

## Before going headless

1. In **ROB Viper → Preferences… → Network watch**, enable **Monitor this Mac’s network**. Verify that the background scanner is active and a fresh check appears.
2. Turn on **Speak status changes**. Select **Outages**, **DNS failures**, **Recovery**, **Monitor unavailable** or **Slow or partial connections** as needed. Select **Test voice** and listen at the robot. A successful software result alone cannot confirm speaker volume or routing.
3. Set **Confirm trouble after** to 2, 3 or 5 consecutive checks. Checks run about every ten seconds. Three checks are the default. Recovery takes two healthy checks.
4. In Cerebro, choose **Window → Service Status…** or the brain icon labeled **System Services**. Under **Connections**, select **Show details** beside **ROB Viper**. Look for **Network Online**, **Speech On** and a recent **Age**. Where available, the expanded row shows the interface, fastest public connection time, gateway reply and DNS result. **Refresh** rereads cached state. It never starts a scanner or changes settings.

![System Services showing the expanded ROB Viper row with Network Online, Speech On, a gateway reply and a resolved lookup.](images/network-watch/cerebro-viper-online.png)

*Synthetic healthy example. The interface name alone does not establish which wireless network a client uses.*

## When the robot reports trouble

1. Check the expanded row. **Network Checking** means the latest check differs from the last confirmed condition. **Degraded** can indicate a partial connection, slow checks, a failed DNS lookup or a problem speaking or saving history. Use **Test voice** for an alert failure, and check space and permissions for a history failure.
2. For **Network Internet down**, compare another device at the same time. The example below shows the local router answering while both public checks failed. **Local path down** and **Unreachable** describe other observations from this Mac. They cannot establish a provider outage, an attack or another device’s status.

![Expanded ROB Viper row showing Unavailable and Network Internet down while the gateway replied.](images/network-watch/cerebro-viper-internet.png)

*Synthetic outage example. The row reflects the robot’s path. A robot attached to a mesh satellite by Ethernet can still depend on the satellite’s wireless backhaul.*

3. If the row says **Unknown** with **Stale**, check scanner availability in ROB Viper. A report or enabled measurement older than 45 seconds is stale. **No report**, **Unreadable** and **Clock mismatch** also leave network status unknown. For **Disabled**, turn monitoring back on in ROB Viper. Wait for a fresh result before drawing conclusions.

![ROB Viper row showing Unknown with Network Stale and a report older than 45 seconds.](images/network-watch/cerebro-viper-stale.png)

*Synthetic gap example. A sleeping or unpowered Mac cannot observe an outage or announce it.*

4. In **Network watch**, choose **Show history in Finder**. Each day’s file uses UTC. Compare the original checks with the confirmed changes. Preserve the relevant interval before the 14-day history expires.

## Data and verification

The scanner checks the default path and gateway, tries TCP port 443 on 1.1.1.1 and 8.8.8.8, and asks the Mac to resolve example.com. DNS answers can be cached. These are lightweight reachability checks. The recipients can see ordinary connection or resolver traffic. Cerebro reads the local status file in the background while its panel is open. It does not send these measurements to a model, speak a second copy of the alert or control the scanner.

The three captures above use the actual AppKit System Services window with only the ROB Viper service supplied. All readings are synthetic. Run `Scripts/test-viper-status.sh` for offline checks, or pass a new output directory to capture the three examples without opening the robot app.
