import Toybox.Application;
import Toybox.Lang;
import Toybox.WatchUi;

class KhanhWatchFaceApp extends Application.AppBase {
    function initialize() { AppBase.initialize(); }
    function getInitialView() as [Views] or [Views, InputDelegates] {
        return [new KhanhWatchFaceView()];
    }
    function onNightModeChanged() as Void { WatchUi.requestUpdate(); }
    function onSettingsChanged() as Void { WatchUi.requestUpdate(); }
}

function getApp() as KhanhWatchFaceApp {
    return Application.getApp() as KhanhWatchFaceApp;
}
