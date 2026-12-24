package app.openskydive.agent;

import android.content.Context;
import android.security.keystore.*;
import android.util.Base64;
import javax.crypto.*;
import javax.crypto.spec.GCMParameterSpec;
import java.security.KeyStore;
import java.io.IOException;
import org.json.JSONArray;

final class Profile {
    private static final String ALIAS="app.openskydive.agent.model.v1";
    private static KeyStore store() throws Exception {
        KeyStore store=KeyStore.getInstance("AndroidKeyStore");store.load(null);return store;
    }
    private static SecretKey secret(boolean create) throws Exception {
        KeyStore vault=store();
        if(vault.containsAlias(ALIAS))return (SecretKey)vault.getKey(ALIAS,null);
        if(!create)throw new IOException();
        KeyGenerator gen=KeyGenerator.getInstance("AES","AndroidKeyStore");
        gen.init(new KeyGenParameterSpec.Builder(ALIAS,KeyProperties.PURPOSE_ENCRYPT|KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build());
        return gen.generateKey();
    }
    static void save(Context c,Plan.Config config)throws Exception {
        if(!config.cloud()) throw new IOException();
        Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE,secret(true));
        byte[] raw=new JSONArray().put(config.endpoint).put(config.model).put(config.key).toString().getBytes("UTF-8");
        byte[] data=cipher.doFinal(raw);
        if(!c.getSharedPreferences("provider",0).edit().putString("iv",Base64.encodeToString(cipher.getIV(),2))
            .putString("data",Base64.encodeToString(data,2)).commit())throw new IOException();
    }
    static String[] load(Context c)throws Exception {
        android.content.SharedPreferences prefs=c.getSharedPreferences("provider",0);
        if(!prefs.contains("data"))return null;
        Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE,secret(false),new GCMParameterSpec(128,Base64.decode(prefs.getString("iv",""),2)));
        JSONArray arr=new JSONArray(new String(cipher.doFinal(Base64.decode(prefs.getString("data",""),2)),"UTF-8"));
        return new String[]{arr.getString(0),arr.getString(1),arr.getString(2)};
    }
    static void clear(Context c)throws Exception {
        store().deleteEntry(ALIAS);
        c.getSharedPreferences("provider",0).edit().clear().apply();
    }
}
