package app.openskydive.agent;

import android.app.Activity;
import android.os.Bundle;
import android.widget.*;
import android.text.InputType;

public class Fixture extends Activity {
    @Override public void onCreate(Bundle saved) {
        super.onCreate(saved);
        LinearLayout column=new LinearLayout(this);column.setOrientation(LinearLayout.VERTICAL);
        column.setPadding(60,230,60,0);
        EditText field=new EditText(this);field.setHint("Draft");
        Button preview=new Button(this);preview.setText("Preview");preview.setAllCaps(false);
        TextView result=new TextView(this);result.setText("Waiting");
        EditText secret=new EditText(this);secret.setHint("Protected");
        secret.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        preview.setOnClickListener(v->result.setText("Preview: "+field.getText()));
        column.addView(field);column.addView(preview);column.addView(result);column.addView(secret);
        setContentView(column);
    }
}
