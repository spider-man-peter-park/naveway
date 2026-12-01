enum BobLifecycle {
    static let source = #"""
    (() => {
      "use strict";
      const clock=globalThis.__bobClock, cancelled=globalThis.__bobCancelled, command=globalThis.__bobSockets;
      delete globalThis.__bobClock; delete globalThis.__bobCancelled; delete globalThis.__bobSockets;
      globalThis.$env=Object.freeze(JSON.parse(globalThis.__bobHostEnvironment)); delete globalThis.__bobHostEnvironment;
      function signal() {
        const listeners=new Set();
        return Object.freeze({
          send(value) { for (const entry of [...listeners]) if (listeners.has(entry)) entry(value); },
          subscribe(callback) {
            if (typeof callback!=="function" || listeners.size>=256) throw Error("Invalid signal subscription or too many subscribers.");
            const entry=value=>callback(value);
            listeners.add(entry);
            return Object.freeze({dispose() { listeners.delete(entry); }});
          },
          removeAllSubscriber() { listeners.clear(); }
        });
      }
      globalThis.$signal=Object.freeze({new:signal});
      const querySignal=signal(), timers=new Map(), sockets=new Map();
      let timerID=0, nextSocket=0, stopped=false;
      globalThis.$timer=Object.freeze({
        schedule(o) {
          if (stopped || !o || !Number.isFinite(o.interval) || o.interval<=0 || typeof o.handler!=="function" || timers.size>=64)
            throw Error("Invalid timer or too many active timers.");
          const id=++timerID, interval=Math.max(0.01,o.interval);
          timers.set(id,{next:clock()+interval,interval,repeats:!!o.repeats,handler:o.handler});
          return id;
        },
        invalidate(id) { timers.delete(id); }
      });
      function native(op) {
        const result=JSON.parse(command(JSON.stringify(op)));
        if (result.error) throw Error(result.error);
        return result;
      }
      function createSocket(options) {
        if (stopped || !options || nextSocket>=32) throw Error("Invalid socket or the request socket limit was reached.");
        const id=++nextSocket, listeners=new Map(); let state=3;
        const deliver=(type,...args)=>{ for (const fn of listeners.get(type)||[]) fn(socket,...args); };
        const send=(type,value)=>native({id,op:"send",type,value});
        const socket={
          get readyState(){return state;},
          open(){
            if (state!==3) return;
            state=0; sockets.set(id,receive);
            try { native({id,op:"open",options}); }
            catch(e) { state=3; sockets.delete(id); deliver("Error",{message:e.message,code:1,type:"connection"}); }
          },
          close(o={}){ if(state<2){native({id,op:"close",code:o.code??1000});state=2;} },
          sendString(text){if(typeof text!=="string") throw Error("Expected text.");send("text",text);},
          sendData(data){if(!$data.isData(data)) throw Error("Expected $data.");send("binary",data.toBase64());},
          ping(data){send("ping",data==null?"":data.toBase64());}, pong(data){send("pong",data==null?"":data.toBase64());}
        };
        function receive(event) {
          switch(event.type) {
            case "Open": state=1; deliver("Open"); break;
            case "Close": state=3; sockets.delete(id); deliver("Close",event.code,event.value||""); break;
            case "Error": deliver("Error",{message:event.value,code:event.code||1,type:"connection"}); break;
            case "ReceiveString": deliver(event.type,event.value); break;
            default: deliver(event.type,$data.fromBase64(event.value||""));
          }
        }
        for(const event of ["Open","Close","Error","ReceiveString","ReceiveData","ReceivePing","ReceivePong"]) {
          socket["listen"+event]=fn=>{
            const callbacks=listeners.get(event)||[];
            if(typeof fn!=="function" || callbacks.length>=32) throw Error("Invalid socket listener.");
            callbacks.push(fn);listeners.set(event,callbacks);
          };
        }
        return Object.freeze(socket);
      }
      globalThis.$websocket=Object.freeze({new:createSocket});
      function pump(){
        if (stopped) return true;
        if (cancelled()) {
          stopped=true; timers.clear(); sockets.clear(); querySignal.send(); querySignal.removeAllSubscriber();
          return true;
        }
        const now=clock();
        for (const [id,timer] of [...timers]) {
          if (timer.next>now || !timers.has(id)) continue;
          if (timer.repeats) timer.next=now+timer.interval; else timers.delete(id);
          timer.handler();
        }
        if (sockets.size) for(const event of native({op:"poll"}).events) sockets.get(event.id)?.(event);
        return false;
      }
      function finish(){stopped=true;timers.clear();sockets.clear();querySignal.removeAllSubscriber();}
      globalThis.__bobQueryLifecycle={querySignal,pump,finish};
      return pump;
    })()
    """#
}
