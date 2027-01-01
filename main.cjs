const {app,BrowserWindow}=require('electron');
const path=require('node:path');
app.setPath('userData',path.join(app.getPath('appData'),'Louest Cardio Demo'));
let win;
if(!app.requestSingleInstanceLock()){app.exit(0);}else{
app.on('second-instance',()=>{if(win&&!win.isDestroyed()){if(win.isMinimized())win.restore();win.focus();}});
app.whenReady().then(()=>{
win=new BrowserWindow({width:1280,height:800,webPreferences:{contextIsolation:true,nodeIntegration:false,sandbox:true}});
win.webContents.setWindowOpenHandler(()=>({action:'deny'}));
win.webContents.on('will-navigate',e=>e.preventDefault());
win.webContents.on('will-prevent-unload',e=>e.preventDefault());
win.on('closed',()=>{win=null;app.exit(0);});
win.loadFile(path.join(__dirname,'index.html'));
});
app.on('window-all-closed',()=>app.exit(0));
}
